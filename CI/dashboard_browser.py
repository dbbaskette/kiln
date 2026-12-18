"""Optional, disposable Linux browser check. Requires Chromium, chromedriver and Selenium."""
import fcntl
from pathlib import Path
import tempfile
import threading

from selenium import webdriver
from selenium.webdriver.chrome.service import Service
from selenium.webdriver.common.by import By
from selenium.webdriver.support.ui import WebDriverWait

import dashboard
import kiln_ci as ci
from test_dashboard import fixture


def check():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        ci.ROOT, ci.HOME, ci.AGENT = root, root, root / "agent"
        run = fixture()
        folder = root / "runs" / run["id"]
        folder.mkdir(parents=True)
        ci.write(folder / "run.json", run)
        queued = dict(fixture(), id="b"*32, status="Queued", queueTicket=43,
                      queueStage="Waiting for the local runner", admitted=None, sourceName="Orders")
        other = root / "runs" / queued["id"]
        ci.write(other / "run.json", queued)
        tls, _ = dashboard.identity(root, "127.0.0.1", "")
        config = webdriver.ChromeOptions()
        config.accept_insecure_certs = True  # isolated test profile and loopback-only test server
        for arg in ("--headless=new", "--no-sandbox", "--disable-dev-shm-usage", "--disable-background-networking"):
            config.add_argument(arg)
        with dashboard.Server("127.0.0.1", "127.0.0.0/8", "", tls, 0) as server, \
                (folder / "lease").open("a") as first, (other / "lease").open("a") as second:
            fcntl.flock(first, fcntl.LOCK_EX)
            fcntl.flock(second, fcntl.LOCK_EX)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                with webdriver.Chrome(service=Service("/usr/bin/chromedriver"), options=config) as browser:
                    browser.set_window_size(390, 844)
                    browser.get("https://" + server.hosts[0])
                    wait = WebDriverWait(browser, 18)
                    def element(name):
                        return browser.find_element(By.ID, name)
                    wait.until(lambda _: element("pairing").is_displayed())
                    assert not element("board").is_displayed()
                    element("code").send_keys(server.sessions.code)
                    browser.find_element(By.TAG_NAME, "button").click()
                    wait.until(lambda _: element("board").is_displayed())
                    assert "Integration" in element("active").text and "postgres" in element("active").text
                    assert "Orders" in element("queue").text and "#1" in element("queue").text
                    assert "Trivy" in element("active").text
                    assert "private" not in element("board").text
                    assert browser.execute_script("return document.documentElement.scrollWidth <= innerWidth")
                    assert not browser.execute_script("return document.cookie")
                    print("Phone pairing, queue, pipeline, services and scan passed", flush=True)
                    browser.set_window_size(1200, 880)
                    run.update(status="Passed", finished=180, cleaned=True)
                    ci.write(folder / "run.json", run)
                    wait.until(lambda _: "Catalog" in element("recent").text)
                    assert "Runner" not in element("recent").text
                    browser.refresh()
                    wait.until(lambda _: element("board").is_displayed())
                    assert browser.execute_script("return document.documentElement.scrollWidth <= innerWidth")
                    with server.sessions.lock:
                        server.sessions.devices.clear()
                    wait.until(lambda _: element("pairing").is_displayed())
                    assert not element("board").is_displayed()
                    print("Live update, desktop, session persistence and revocation passed", flush=True)
            finally:
                server.shutdown()


if __name__ == "__main__":
    check()
