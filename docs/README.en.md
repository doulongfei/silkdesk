# SilkDesk

[Project page](https://silkdesk.doufei.eu.org/) · [Download 1.1.0 for Apple Silicon](https://github.com/doulongfei/silkdesk/releases/download/v1.1.0/SilkDesk-1.1.0-arm64.dmg) · [Release notes and SHA-256](https://github.com/doulongfei/silkdesk/releases/tag/v1.1.0) · [中文](../README.md)

Control your Mac from a browser on a private network. Switch displays, customize Mac and Windows shortcuts, protect the local monitors with a software privacy screen and reconnect after short interruptions. Use Tailscale or the integrated Caddy gateway with a trusted LAN or VPN.

**v1.1.0 is the stable baseline for future development and in-app updates.** On a Mac with all four permissions already granted, updating to this version preserved Screen Recording, Accessibility, Launch at Login and Lock Screen input. No new approval was required. [Verification notes in Chinese](Permissions-Upgrade.zh-CN.md#实机验证)

SilkDesk 1.1.0 targets Apple Silicon with macOS 13 or later. To upgrade from a previous stable or Beta release, save your work, end active sessions and click the version number or update arrow in the lower left of the Mac window. After restarting, check Launch at Login and Lock Screen input. If both need approval, check background activity first. Updates started by 1.0.0 still use the older installer. Updates started by 1.0.1 and later keep the original app directory. If migrating from TailRemote, quit the old host and disable its login item and remote unlock before switching. Verify the DMG checksum, drag SilkDesk.app to Applications, eject the image and launch from Applications. Grant Screen Recording and Accessibility to SilkDesk. This build is self-signed and has not been notarized by Apple. SilkDesk does not import permissions, credentials or CA trust from TailRemote.

Use the URL provided by the host from a second computer. For LAN HTTPS, compare the exported public CA fingerprint on both devices before trusting it. Never expose the direct-access port to the public internet. Test privacy protection on every monitor before using sensitive content. System windows can appear above software covers. Press Control + Option + Shift + P on the host's physical keyboard for local takeover.

Independent derivative of [Lewis Orton's TailRemote](https://github.com/LewisOrton/tailremote), modified by doulongfei from 2026-12-24. Published under the [GNU AGPL v3](../LICENSE) without warranty. See [third-party notices](../THIRD_PARTY_LICENSES.md) and [build instructions](Maintenance.md).
