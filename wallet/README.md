# 🛡️ IBITI Guardian — wallet with the Concordium integration

<p align="center">
  <img src="assets/logo/icon.png" alt="IBITI Guardian logo" width="160">
</p>

<p align="center"><b>A non-custodial crypto wallet with a voice and text AI assistant that acts only inside the owner's rules.</b></p>

<p align="center">
  <a href="https://youtu.be/tYzeJUziJhE"><img src="https://img.shields.io/badge/demo-video-red?style=for-the-badge&logo=youtube" alt="Demo video"></a>
  <a href="../README.md"><img src="https://img.shields.io/badge/project-README-blue?style=for-the-badge&logo=github" alt="Project README"></a>
  <a href="LICENSING.md"><img src="https://img.shields.io/badge/license-source--available-orange?style=for-the-badge" alt="License: IBITI Labs Guardian License 1.0"></a>
</p>

This folder is the full IBITI Guardian wallet (Flutter, Android) **with the Concordium integration**. It builds as
the separate app **«Guardian Concordium»** (`com.ibiti.guardian.concordium`), which installs next to the
regular IBITI Guardian. The project overview, the on-chain proof and the bridge are in the
[main README](../README.md). What changed for Concordium and how to build it is in
[`CONCORDIUM.md`](CONCORDIUM.md).

---

## AI modes

The owner chooses how much the AI may do (Security → AI Center). Raising the mode needs the PIN.

| Mode | What the AI does | Paying another AI agent (Concordium) |
| --- | --- | --- |
| **Advisor** | Only explains and advises. It opens, prepares and sends nothing. | Never pays. |
| **Manual** | Prepares the action (fills the window or the order). The owner checks it and confirms with the PIN. | A confirmation card for every payment: amount, the agent's badge, network, fee. Then the PIN. |
| **Autonomous** | Carries out what the owner asks within the daily limit, the AI mandate (assets, networks, venues, position cap) and EPK protection. With «Confirm AI actions with PIN» on (the default), every action still shows the card and asks for the PIN. | Pays by itself within the agent payment limits (per payment, per day), unless PIN confirmation is on. |

In every mode:
- over a limit, the action is refused, and the AI says which limit and where the owner can raise it;
- outside the mandate, or during an emergency pause, the action is refused too;
- the AI cannot change limits or rules.

## What the wallet does

- **Voice and text AI assistant.** Push-to-talk and chat, in the user's language. Wallet actions and market
  analysis.
- **Policy engine.** Daily and per-transaction limits, slippage and price-impact caps, trusted addresses and
  contracts. Every action is checked before it leaves the device.
- **EPK (Eternal Permission Kernel).** An on-chain permission module for smart accounts that governs what the
  AI may do. It is deployed on BSC testnet; the policy is also enforced locally.
- **Multi-chain wallet.**
  - Embedded non-custodial wallets: Privy, Google sign-in.
  - EVM networks: BSC, Ethereum, Polygon, Arbitrum, Base.
  - Also Solana and Tron.
- **Exchanges.** Spot trading on MEXC, OKX, Gate.io and Binance through encrypted API keys.
- **Security.**
  - Safe Scan and Panic: find and revoke risky token approvals.
  - A dApp browser with per-site consent and a readable transaction preview.
  - Transaction history.
- **Concordium.**
  - Assistant tools `check_agent_badge`, `get_concordium_agent` and `buy_risk_reading`.
  - The AI permission «Pay verified AI agents».
  - Agent payment limits.
  - The Security → Concordium Trust screen.
  - Linking the wallet's EVM address to the agent (CIS-8), signed by the wallet's own key.

## Build

```bash
git clone https://github.com/VOVAN1980/ibiti-guardian-concordium.git
cd ibiti-guardian-concordium/wallet
flutter pub get
```

1. Copy [`secrets.example/`](secrets.example) to `secrets/` and fill in your own keys. The keys are Privy
   (sign-in), OpenAI (the assistant), and Moralis, Ankr, 0x and Jupiter (balances and swaps). The swap keys
   may stay empty for the Concordium part.
2. Start the bridge from `../bridge` (see the main README). It writes its app token to
   `bridge/data/app-token.txt`.
3. Build with that token, install, and connect the phone to the bridge:

   ```bash
   flutter build apk --profile --dart-define=CONCORDIUM_BRIDGE_TOKEN=<contents of bridge/data/app-token.txt>
   adb install build/app/outputs/flutter-apk/app-profile.apk
   adb reverse tcp:8787 tcp:8787
   ```

Details, including the Privy dashboard settings, are in [`CONCORDIUM.md`](CONCORDIUM.md).

Tests: `flutter test` runs 1,500+ tests. To run only the Concordium part:
`flutter test test/services/concordium test/screens/concordium`.

## License

IBITI Guardian is **source-available, not open source**. It is published under the
**IBITI Labs Guardian License 1.0**. You may read and audit the code, build and test it privately, use an
official build for yourself, and contribute. Hackathons and other competitions, commercial use, and publishing
or distributing the app or a modified version require written permission from IBITI Labs
(info@ibiticoin.com).

See [LICENSE](LICENSE) for the terms and [LICENSING.md](LICENSING.md) for a plain-words summary.
Third-party code and sound effects keep their own licenses ([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
The bridge and the rest of this repository outside `wallet/` are under Apache-2.0 (see the main README).
