# Network & Ports

A web server in a container can serve your Mac and your phone while the database stays private. Choose access separately on each forward. Open **Manage → Network & Ports** or search for “ports” with **⌘K** to see what Kiln is forwarding.

![Kiln showing shared and private services](images/network-ports.png)

## Try it with a web container

1. Open **Containers → New… → Use preset → Web server**. For an existing container, stop it and choose **… → Edit**.
2. In **Ports & folders**, keep networking on. Set the Mac port to `8080` and guest port to `80`. If Kiln reports a conflict, change only the Mac port.
3. Choose **Local network** on the web port. Check the addresses in the warning. Leave other ports set to **This Mac only**.
4. Choose **Create & Start** or **Save & Start**. Open the localhost link on the Mac. In **Network & Ports**, scan the shared link’s QR code with your phone or copy the address to another device. For example, if the Mac has address `192.168.1.42`, use `http://192.168.1.42:8080`.
5. Stop the container to close its ports. To keep it private on future starts, edit the rule and select **This Mac only**. A manually started container keeps running and sharing its ports when you quit Kiln.

## Choose an audience

| Network access | Where Kiln listens |
| --- | --- |
| This Mac only | IPv4 loopback, `127.0.0.1`. Default for new ports and existing container mappings. |
| Local network | Loopback and private IPv4 addresses on active Wi-Fi or Ethernet interfaces (`en*`). Automatic selection excludes tunnels, VM bridges and public IP addresses. |
| Specific interface | Loopback and the selected interface’s current IPv4 addresses. Check the name and address carefully, especially on a VPN or an interface with a public address. |

These choices control the **listening address**. Anyone who can route to that address and port may reach the service. Kiln adds no authentication to a forward. Use trusted networks and keep databases, admin consoles and unprotected development tools private.

The Mac port must be unique. Kiln reserves `5001` for the private OCI registry. Forwarding supports IPv4 TCP. **Auto**, **HTTP**, **HTTPS** and **TCP** control how Kiln displays or opens an address. Selecting HTTPS on a port requires the service to already speak TLS.

## Choose a workload

- **Tart VM** — Open **Network → TCP forwarding → Add port**, choose access and click **Save network**. Start the guest from Kiln. The relay waits for a guest IPv4 address and closes when the VM or Kiln exits. Restart from Kiln to reapply the rules. Clones start without inherited forwards. Existing **Softnet ports** remain separate and use Softnet’s outgoing interface.
- **Emulated PC** — Open a saved, stopped PC. In **Hardware**, enable NAT, add a port and click **Save Changes**. QEMU owns the forwards while the PC runs.
- **Development environment** — In **Develop → Environments**, choose access before launch. Only the HTTP or HTTPS app gateway is shared. The next launch defaults to private. HTTPS uses a temporary self-signed certificate, so other devices may show a trust warning. Stop the environment to close the gateway.

## If another device cannot connect

- Test the localhost link on the Mac first. The service inside the guest must listen on its network address or `0.0.0.0`. A server bound only to the guest’s own `127.0.0.1` cannot receive forwarded requests.
- Use the shared IP on the other device. The lock marks a Mac-only address. **Shared only** filters out private addresses. The list shows configured listeners, so a link can appear before the app finishes starting.
- Check for a macOS incoming-connections prompt for the process serving the port, such as **TartContainers**. Keep the firewall enabled. Guest Wi-Fi client isolation or a VPN can also prevent device-to-device access.
- After an address change, check the selected network and restart the workload. Kiln resolves the chosen interfaces at launch. A missing interface causes a startup error. A bridged VM may also be reachable at its own IP independently of Kiln’s port list.
