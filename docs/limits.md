# Known limits

## Apps

- **Play Integrity:** apps with a strict check, as many for banking and payment, mostly do not work. Others that use Google's services often
  run with microG.
- **Widevine** is not there. Apps that insist on it, as many for streaming do, do not work, or not fully.
- **A game closes right after it has loaded, with microG:** decline its sign-in to Google Play Games. microG does not offer everything
  some games ask of it. Signed in already: microG's settings, Google accounts, the menu, managed game accounts, change the account for games, sign out.
- **Some apps start only with the Play Store itself,** because Google Play delivers their code encrypted, for example Ticket to Ride.
- **32-bit apps** do not run: AHL is 64-bit only.
- **No phone calls and no mobile data** through AHL. SIM, network state and SMS come from the desktop's modem.
- **No VPN apps.** AHL uses the desktop's network.

## Computers

- **NVIDIA** graphics should work with the system's Vulkan driver, but are not tested yet; please tell me how it goes. Tested: AMD, Intel (UHD 630) and, more briefly, Qualcomm Adreno 640.
- **arm64** is newer and much less tested than x86_64.

What your desktop needs a hand with is in [Help](help.md#tips-for-your-desktop).
