# SilkDesk

[Project page](https://git.doufei.eu.org/silkdesk/) · [Download 1.0.0-beta.1 for Apple Silicon](https://github.com/doulongfei/silkdesk/releases/download/v1.0.0-beta.1/SilkDesk-1.0.0-beta.1-arm64.dmg) · [Release notes and SHA-256](https://github.com/doulongfei/silkdesk/releases/tag/v1.0.0-beta.1) · [中文](../README.md)

Control your Mac from a browser on a private network. Switch displays, customize Mac and Windows shortcuts, protect the local monitors with a software privacy screen and reconnect after short interruptions. Use Tailscale or the integrated Caddy gateway with a trusted LAN or VPN.

The first Beta targets Apple Silicon with macOS 13 or later. Quit the old TailRemote host and disable its login item and remote unlock before switching. Verify the DMG checksum, drag SilkDesk.app to Applications, eject the image and launch from Applications. Grant Screen Recording and Accessibility to SilkDesk. This build is self-signed and has not been notarized by Apple. Old permissions, credentials and CA trust are not imported.

Use the URL provided by the host from a second computer. For LAN HTTPS, compare the exported public CA fingerprint on both devices before trusting it. Never expose the direct-access port to the public internet. Test privacy protection on every monitor before using sensitive content. System windows can appear above software covers. Press Control + Option + Shift + P on the host's physical keyboard for local takeover.

Independent derivative of [Lewis Orton's TailRemote](https://github.com/LewisOrton/tailremote), modified by doulongfei from 2026-12-24. Published under the [GNU AGPL v3](../LICENSE) without warranty. See [third-party notices](../THIRD_PARTY_LICENSES.md) and [build instructions](Maintenance.md).
