# Kiln Secrets

Use one local development credential in several trusted workloads. Kiln saves its value in this Mac’s Keychain. The project stores a reference, such as `catalog/database`. A teammate can use the same reference with a different credential on their Mac.

![Kiln Secrets showing an example credential, two grants and a copyable project mapping](images/secrets.png)

## Try it with a disposable password

1. Open **Manage → Kiln Secrets → New secret**. Enter `demo/password`, click **Generate**, and save it. This creates 32 random bytes represented as hexadecimal text. New items have no workload access.
2. Create a Linux container using `alpine:3.22`. Set the command to the following line.

   ```sh
   /bin/sh -ec 'test -s "$PASSWORD_FILE" && echo "Password file is ready"'
   ```

3. In **Secrets**, choose **Attach → demo/password**. Use `PASSWORD` as the key and **File** for delivery. Confirm **Grant Container access** for this container. A grant takes effect immediately, even if you later cancel the editor.
4. Start the container. If macOS prompts you, verify the requesting helper is KilnContainers. Look for “Password file is ready” in Logs. The test exits without printing the password.
5. Return to **Kiln Secrets** and select the item to see its use count and latest access. Revoke access and start the same container again to see the denial. Delete the demo item and container when finished.

## Move off a .env file

Choose **Import .env…** and select a regular UTF-8 file with up to 100 single-line entries and 256 KB total. Kiln shows the names and preselects likely credentials. Review the selection. Existing names, empty values and invalid values are skipped. Duplicate names or malformed lines stop parsing. The importer strips surrounding quotes and accepts an optional `export` prefix. It does no shell evaluation, interpolation or escape expansion. Enter complex values directly.

Attach each imported reference to the container or step that needs it. Remove conflicting plain environment entries before saving. After verifying the new configuration, remove old plaintext copies and rotate any credentials previously committed or shared. Import leaves the original file alone. Kiln flags likely plaintext variable names in saved containers and project service settings. This is a naming heuristic.

## Pick how your app reads the value

| Delivery | What the process receives | Use it when |
| --- | --- | --- |
| **File** (default in the editor) | `API_KEY_FILE=/run/secrets/API_KEY` with the value in a mode `0400` file on tmpfs | The app supports a file path and its startup image includes `/bin/sh`, `base64` and `chmod`. |
| **Variable** | `API_KEY` in the runtime environment | The app requires a variable or the image lacks a shell. Child processes may inherit the value. |

File delivery uses standard input during startup. The file belongs to the initial process user. Check permissions if an entrypoint changes users. Each workload supports up to 16 references. File mode reserves both the key and its `_FILE` name. Keep the guest’s `/run/secrets` free of other mounts.

## Use in a project

Choose **Manage** to grant access for each purpose. **Development** covers the project’s environment application. **Local CI** covers its ordinary Linux checks. **Agent CI** covers managed agent checks, including Hybrid. Giving an agent permission to run a check with a credential means the code it runs can access that credential. The host agent does not receive it directly from the vault. These grants apply to the project path and purpose across future code and configuration changes. Use only trusted projects, images and branches.

The Linux pipeline editor offers **Secrets** per step. Or use a mapping under a Linux step in `.kiln-ci.yml`. Save or refresh the registered pipeline after changing it.

```yaml
steps:
  - name: Check credentials
    image: alpine:3.22
    secrets:
      API_KEY: {ref: shared/api, delivery: file}
      SERVICE_TOKEN: {ref: demo/token, delivery: env}
    run: |
      test -s "$API_KEY_FILE"
      test -n "$SERVICE_TOKEN"
```

For a development environment, put the same mapping under `application` in `.kiln.yml`. An object with just `ref` uses file delivery. The shorthand `SERVICE_TOKEN: demo/token` uses a variable. **Copy** in Kiln Secrets copies a mapping containing only the reference.

Before unattended runs, select the item and choose **Check Keychain access…**. The bundled helper attempts a read without returning or displaying the value. If macOS asks, choose **Always Allow** only for a helper you trust. A one-time approval may prompt again, and replacing a locally signed build can require new approval. Unattended jobs fail if Keychain needs interaction. Missing grants, missing items and expired items also block launch.

## Rotation and boundaries

- **Rotate** updates the local copy and keeps its grants. Change the credential at its provider too. Restart workloads to pick up new values. Revoking access, expiration and deletion affect future launches. Stop active workloads separately.
- **Expiry reminders** are optional. While open, Kiln can send a generic daily alert about items expired or due within seven days. Grant history shows successful reads, including reads before a failed start. Each item keeps counters for up to 100 recent grant identities.
- The standard local container store and CI controller are required. The feature covers standalone Linux containers, Linux pipeline steps and environment applications. It does not inject into macOS VMs, GitHub runners, the registry, scanner jobs or separate CI service definitions. Generated test-service credentials retain their existing lifecycle. Duplicating container settings omits bindings.
- The runtime masks exact text and standard Base64 matches in captured container output. Protected CI steps skip shared package caches. Interactive terminals, transformed output, artifacts, guest disks and writable mounts can still expose data. Treat software running on the Mac and any granted workload as trusted. Never print credentials or use production secrets for an untrusted build.
