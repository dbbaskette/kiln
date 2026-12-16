import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import uuid
from unittest.mock import patch

import guest_storage
import storage as disk
import tart_ci as ci


class StorageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.vm = self.root/"vms"/"fixture"
        self.vm.mkdir(parents=True)
        self.img = self.vm/"disk.img"
        self.config = self.vm/"config.json"
        self.config.write_text("{}")
        self.img.write_bytes(b"K"*1024*1024 + bytes(6*1024*1024))
        self.request = dict(key="fixture", action="compact",folder=self.vm.stat().st_ino,inode=self.img.stat().st_ino)
        patcher = patch.multiple(disk, TART=self.root, PCS=self.root/"Emulated", CI=self.root/"ci",
                                 CONTAINERS=self.root/"containers",REGISTRY=self.root/"registry")
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_reserve(self):
        with patch.object(ci,"ROOT",self.root):
            ci.write(self.root/"storage-policy.json",{"reserve":10000})
            with patch("shutil.disk_usage",return_value=shutil.disk_usage(self.root)._replace(free=1000)):
                with self.assertRaisesRegex(ci.Issue,"reserve"):
                    ci.Pipeline.check_storage(None)
            ci.write(self.root/"storage-policy.json",{"reserve":0})
            ci.Pipeline.check_storage(None)

    def test_layout_and_golden_guards(self):
        for name in ("overlay.asif","manifest.json","state.vzvmsave","qemu.pid"):
            (self.vm/name).touch()
            with self.assertRaises(ValueError):
                disk.optimize(self.request)
            (self.vm/name).unlink()
        (self.root/"kiln-golden").mkdir()
        (self.root/"kiln-golden/catalog.json").write_text('{"images":[{"name":"Fixture"}]}')
        with self.assertRaisesRegex(ValueError,"Protected"):
            disk.optimize(self.request)

    def test_foreign_disk_and_changed_folder(self):
        with self.assertRaises(ValueError):
            disk.optimize(dict(self.request,folder=0))
        with self.assertRaises(ValueError):
            disk.optimize(dict(self.request,inode=0))
        linked = self.root/"second"
        linked.hardlink_to(self.img) if hasattr(linked,"hardlink_to") else os.link(self.img,linked)
        with self.assertRaisesRegex(ValueError,"link"):
            disk.optimize(self.request)

    def test_active_tart_lock(self):
        with self.config.open("r+") as f:
            fcntl.lockf(f,fcntl.LOCK_EX)
            reply = subprocess.run([sys.executable,"-I",disk.__file__],input=json.dumps(self.request),text=True,
                                   capture_output=True,env=dict(os.environ,TART_HOME=str(self.root)))
            self.assertNotEqual(reply.returncode,0)
            self.assertIn("busy",reply.stdout)

    def test_failed_verify_never_swaps(self):
        with patch.object(disk,"private_bytes",return_value=7000000), patch.object(disk,"compare",side_effect=ValueError("verify")):
            with self.assertRaisesRegex(ValueError,"verify"):
                disk.optimize(self.request)
        self.assertEqual(self.img.stat().st_ino,self.request["inode"])
        self.assertFalse(list(self.vm.glob(".kiln-reclaim-*")))

    def test_no_gain_and_analyze_never_replace(self):
        with patch.object(disk,"private_bytes",return_value=1):
            self.assertEqual(disk.optimize(self.request)["saved"],0)
        with patch.object(disk,"private_bytes",return_value=7000000):
            self.assertEqual(disk.optimize(dict(self.request,action="analyze"))["saved"],0)
        self.assertEqual(self.img.stat().st_ino,self.request["inode"])

    @unittest.skipUnless(sys.platform=="darwin","requires APFS")
    def test_post_swap_validation_failure_restores_original(self):
        original = self.img.read_bytes()
        stamp = disk.stamp
        def mismatch(path):
            actual = stamp(path)
            if path == self.img and actual[1] != self.request["inode"]:
                return None
            return actual
        with patch.object(disk,"stamp",side_effect=mismatch):
            with self.assertRaisesRegex(ValueError,"Unexpected swap"):
                disk.optimize(self.request)
        self.assertEqual(self.img.stat().st_ino,self.request["inode"])
        self.assertEqual(self.img.read_bytes(),original)
        self.assertFalse(list(self.vm.glob(".kiln-reclaim-*")))

    @unittest.skipUnless(sys.platform=="darwin","requires APFS")
    def test_real_sparse_swap(self):
        old = self.img.read_bytes()
        result = disk.optimize(self.request)
        self.assertGreater(result["saved"],0)
        self.assertEqual(self.img.read_bytes(),old)
        self.assertNotEqual(self.img.stat().st_ino,self.request["inode"])

    @unittest.skipUnless(sys.platform=="darwin" and shutil.which("qemu-img"),"needs QEMU on macOS")
    def test_qcow_compression_and_snapshot(self):
        key = str(uuid.uuid4()).upper()
        folder = disk.PCS/key
        folder.mkdir(parents=True)
        (folder/"machine.json").write_text(json.dumps(dict(id=key,diskGB=1)))
        target = folder/"disk.qcow2"
        disk.run(shutil.which("qemu-img"),"convert","-f","raw","-O","qcow2",self.img,target)
        req = dict(key="qemu:"+key,pc=True,compress=True,action="compact",folder=folder.stat().st_ino,inode=target.stat().st_ino)
        self.assertGreater(disk.optimize(req)["saved"],0)
        disk.run(shutil.which("qemu-img"),"snapshot","-c","test",target)
        with self.assertRaisesRegex(ValueError,"snapshots"):
            disk.optimize(dict(req,inode=target.stat().st_ino))

    def test_lease_and_retention(self):
        job = self.root/"runs"/("a"*32)
        job.mkdir(parents=True)
        (job/"run.json").write_text(json.dumps(dict(id=job.name,cleaned=False)))
        (job/"lease").touch()
        self.assertEqual(list(disk.interrupted(self.root,0)),[job.name])
        with disk.exclusive(job/"lease"):
            self.assertEqual(list(disk.interrupted(self.root,0)),[])
        first = self.root/"one.ipsw"
        first.touch()
        os.utime(first,(10,10))
        (self.root/"two.ipsw").touch()
        self.assertEqual(disk.installers(self.root,1),[first])

    def test_prepared_registry_only_deletes_owned_unshared_data(self):
        root = disk.REGISTRY/"data/docker/registry/v2"
        runtime = disk.CONTAINERS/"machines/00000000-0000-0000-0000-000000005001/runtime.lock"
        runtime.parent.mkdir(parents=True)
        runtime.touch()
        disk.REGISTRY.mkdir()
        (disk.REGISTRY/"startup.lock").touch()
        def blob(raw):
            key = hashlib.sha256(raw).hexdigest()
            file = root/"blobs/sha256"/key[:2]/key/"data"
            file.parent.mkdir(parents=True)
            file.write_bytes(raw)
            return "sha256:"+key,file
        version = str(uuid.uuid4()).upper()
        repo = "tart-library/prepared-"+version.lower()
        tag = root/"repositories"/repo
        layer, file = blob(b"disk")
        config, shared = blob(b"config")
        _, garbage = blob(b"unrelated")
        ref, manifest = blob(json.dumps(dict(schemaVersion=2,config=dict(digest=config),
            layers=[dict(digest=layer,mediaType="application/vnd.cirruslabs.tart.disk.v2")])).encode())
        def link(name, value):
            path = tag/name
            path.parent.mkdir(parents=True,exist_ok=True)
            path.write_text(value)
            return path
        link("_manifests/revisions/sha256/"+ref[7:]+"/link", ref)
        link("_manifests/tags/base/current/link",ref)
        link("_manifests/tags/base/index/sha256/"+ref[7:]+"/link",ref)
        for name in [layer,config]:
            link("_layers/sha256/"+name[7:]+"/link",name)
        link("../../elsewhere/_layers/sha256/"+config[7:]+"/link",config)
        (self.vm/"nvram.bin").write_bytes(b"data")
        files = ["config.json","nvram.bin","disk.img"]
        stamps = []
        for name in files:
            _,ino,ns,size = disk.stamp(self.vm/name)
            stamps.append(f"{ino}:{size}:{ns//10**9}:{ns%10**9}")
        vault = self.root/"kiln-golden"
        vault.mkdir()
        (vault/"catalog.json").write_text(json.dumps(dict(images=[dict(id=version,name="fixture",identity="vm",
            os="darwin",files=files,stamp=stamps)])))
        prefs = self.root/"library.json"
        settings = dict(machineIdentity="vm",linkedBase=dict(repository=repo,digest=ref,version=version))
        def save():
            prefs.write_text(json.dumps(dict(machines=dict(fixture=settings))))
        save()
        req = dict(action="review-linked", version=version, repo=repo,digest=ref)
        with patch.object(disk,"SUPPORT",self.root),patch.object(disk,"private_bytes",return_value=512):
            report = disk.registry(req)
            self.assertEqual(report["bytes"],1024)
            req.update(action="release-linked",token=report["token"])
            other = self.root/"vms"/"unknown"
            other.mkdir()
            (other/"overlay.asif").touch()
            (other/"manifest.json").write_bytes(manifest.read_bytes())
            with self.assertRaisesRegex(ValueError,"Keep the backing"):
                disk.registry(req)
            shutil.rmtree(other)
            extra = link("_manifests/tags/other/current/link",ref)
            with self.assertRaisesRegex(ValueError,"Other uploads"):
                disk.registry(req)
            extra.unlink()
            settings["explicitPublications"] = {"localhost:5001/"+repo+":base":ref}
            save()
            with self.assertRaisesRegex(ValueError,"explicitly"):
                disk.registry(req)
            del settings["explicitPublications"]
            save()
            with self.assertRaisesRegex(ValueError,"changed"):
                disk.registry(req)
            req.update(token=disk.registry(dict(req,action="review-linked"))["token"])
            disk.registry(req)
        self.assertFalse(tag.exists())
        self.assertFalse(file.exists())
        self.assertFalse(manifest.exists())
        self.assertTrue(garbage.exists() and shared.exists() and self.img.exists())


    def test_registry_offline_and_receipt(self):
        root = disk.REGISTRY/"data/docker/registry/v2"
        def blob(raw):
            key = hashlib.sha256(raw).hexdigest()
            file = root/"blobs/sha256"/key[:2]/key/"data"
            file.parent.mkdir(parents=True)
            file.write_bytes(raw)
            return "sha256:"+key,file
        key, layer = blob(b"layer")
        ref, _ = blob(json.dumps(dict(schemaVersion=2,layers=[dict(digest=key)])).encode())
        link = root/"repositories/kiln/_manifests/revisions/sha256"/ref[7:]/"link"
        link.parent.mkdir(parents=True)
        link.write_text(ref)
        _, garbage = blob(b"unlinked")
        self.assertEqual(disk.registry_plan(root),([garbage],1))
        runtime = disk.CONTAINERS/"machines/00000000-0000-0000-0000-000000005001/runtime.lock"
        runtime.parent.mkdir(parents=True)
        runtime.touch()
        (disk.REGISTRY/"startup.lock").touch()
        with disk.exclusive(runtime), self.assertRaises(BlockingIOError):
            disk.registry(dict(action="registry"))
        with patch.object(disk,"private_bytes",return_value=4096):
            report = disk.registry(dict(action="registry"))
        with self.assertRaises(ValueError):
            disk.registry(dict(action="collect",token="wrong"))
        disk.registry(dict(action="collect",token=report["token"]))
        self.assertFalse(garbage.exists())
        self.assertTrue(layer.exists())
        layer.unlink()
        with self.assertRaisesRegex(ValueError,"Broken"):
            disk.registry_plan(root)

    @unittest.skipUnless(sys.platform=="darwin","macOS guest layout")
    def test_guest_preview_binds_directory(self):
        trash = self.root/".Trash"
        trash.mkdir()
        item = trash/"file"
        item.write_text("test")
        report = guest_storage.inspect(self.root,".Trash")
        item.write_text("changed")
        with self.assertRaises(ValueError):
            guest_storage.inspect(self.root,".Trash",report["token"])
        item.unlink()
        item.symlink_to(self.img)
        with self.assertRaises(ValueError):
            guest_storage.inspect(self.root,".Trash")
        self.assertTrue(self.img.exists())
        item.unlink()
        item.write_text("disposable")
        plan = guest_storage.inspect(self.root,".Trash")
        self.assertEqual(guest_storage.inspect(self.root,".Trash",plan["token"])["count"],0)
        self.assertFalse(item.exists())
