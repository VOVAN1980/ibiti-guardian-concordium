# IBITI Guardian wallet — Concordium integration

This folder holds the full IBITI Guardian wallet (Flutter, Android) with the Concordium integration. It is
published as the separate app **«Guardian Concordium»** (`com.ibiti.guardian.concordium`), so it installs
next to the regular IBITI Guardian and never replaces it.

## What was added

New code:

| File | What it does |
| --- | --- |
| `lib/services/concordium/concordium_bridge.dart` | Client of the bridge: status, badge checks, paid risk readings, audit log, anchor, wallet-side refusals |
| `lib/services/concordium/agent_payment_policy.dart` | The agent payment rules: the asset (CCD or the EUDemo stablecoin), per-payment and daily limits for each asset, and the list of allowed agents. Raising a limit or allowing an agent needs the PIN |
| `lib/services/concordium/concordium_agent_tools.dart` | Assistant tools `check_agent_badge`, `get_concordium_agent`, `buy_risk_reading` |
| `lib/screens/concordium/concordium_trust_screen.dart` | Security → Concordium Trust, including «Link my wallet address»: the PIN, then two signatures by the wallet's own EVM key, and the bridge links the address to the agent (CIS-8) |
| `test/services/concordium/*`, `test/screens/concordium/*` | 48 tests: the gate per AI mode, allowed agents, EUDemo limits, the paid path in CCD and EUDemo, the bridge client, the EVM link, the screen |

Changed code:

- **`lib/services/security/ai_action_gate.dart`** — the one gate every AI money action goes through. It gets
  a new action kind, `agentPayment`, with these rules:
  - Advisor: advice only.
  - Manual: card + PIN for every payment.
  - Autonomous: pays by itself within the limits, unless the owner keeps PIN confirmation on.
  - In every mode it is blocked over a limit of the payment's asset, for an agent not on the allowed list,
    without the permission, with expired AI permissions, during an emergency pause, or with an unknown price.
- **`lib/services/security/ai_control_service.dart`**, **`lib/screens/security/ai_control_screen.dart`** —
  the new AI permission «Pay verified AI agents».
- **`lib/services/assistant/openai_chat_service.dart`** — the tools are offered to the model, with these guards:
  - no payments in voice turns;
  - no payment right after the AI read outside content (web, another agent);
  - at most one payment per request.
- **`lib/services/assistant/guardian_assistant_service.dart`** — requests about agents, badges or the oracle
  go to the AI. The wallet's own send parser does not handle them.
- **`lib/screens/security/widgets/ai_action_confirm_sheet.dart`** — the card shows "Concordium testnet" and the
  agent badge.
- **Android:**
  - its own package `com.ibiti.guardian.concordium` and its own link schemes (`ibitiguardcc`, `ibitiguardiancc`);
  - plain HTTP only to the bridge on `127.0.0.1`.

## Build

1. Flutter 3.41, Android SDK, a phone with USB debugging.
2. Create `secrets/` from [`secrets.example/`](secrets.example) with your own keys:
   - Privy app id and client id (sign-in);
   - an OpenAI key (the assistant);
   - Moralis, Ankr, 0x, Jupiter (balances and swaps; they may stay empty for the Concordium part).

   In the Privy dashboard, allow the app identifier `com.ibiti.guardian.concordium` and the URL scheme
   `ibitiguardiancc`.
3. Start the bridge (see the main README). It writes its app token to `bridge/data/app-token.txt`.
4. Build and connect:

   ```
   flutter build apk --profile --dart-define=CONCORDIUM_BRIDGE_TOKEN=<contents of bridge/data/app-token.txt>
   adb install build/app/outputs/flutter-apk/app-profile.apk
   adb reverse tcp:8787 tcp:8787
   ```

5. In the app: Security → Concordium Trust. In the chat, for example:
   `Ask the IBITI Risk Oracle about an unlimited USDT approval. Token 0x55d398326f99059fF775485246999027B3197955, spender 0x000000000000000000000000000000000000dEaD, BNB Chain.`

Tests: `flutter test` (1,500+). The Concordium part alone: `flutter test test/services/concordium test/screens/concordium`.
