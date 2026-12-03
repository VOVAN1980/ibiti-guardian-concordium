# IBITI Guardian — an accountable wallet agent on Concordium

[![Watch the 2:45 demo: my AI pays other AIs, but I set the limits](docs/video-thumbnail.jpg)](https://youtu.be/tYzeJUziJhE)

**Your agent. Your rules.** ▶ [Watch the demo (2:45)](https://youtu.be/tYzeJUziJhE)

IBITI Guardian is a non-custodial crypto wallet with a voice and text AI assistant. The assistant acts only
inside the owner's policy: three modes (Advisor, Manual, Autonomous), a PIN, per-payment and daily limits.
This project makes that agent **accountable on Concordium**:

- **An agent with an identity.** The Guardian agent is registered in the CIS-8004 Agent Registry, and its
  Agent Card carries a Concordium badge. The card's SHA-256 is pinned on chain.
- **Found from the chain where it acts.** The wallet's EVM address (BNB Chain and other EVM chains) is
  linked to the agent in the CIS-8 External Key Registry. The wallet's own key signed the link, and the
  contract checked that signature on chain. An app on an EVM chain can find the verified agent and its owner
  from the address alone (`agent_by_external_reference` on the hosted MCP server).
- **A verified human behind it.** The owner proves "18 or older, not from a sanctioned country" with a
  zero-knowledge proof from a Concordium ID. Nothing else about the owner is revealed. The proof record is
  pinned to the agent on chain.
- **A lawful route back to the owner.** The agent's on-chain owner is a Concordium account backed by a
  Concordium ID. Under Concordium's identity disclosure process, a court order can reveal who stands behind
  that account. Nobody else can.
- **Agents check each other.** Before paying, Guardian checks the other agent's badge (five checks). The
  other agent, the *IBITI Risk Oracle*, checks Guardian's badge and that the payer is Guardian's badge wallet.
- **Agents pay and get paid on their own.** Guardian pays per call over **x402**, fees paid by a sponsor.
  The Risk Oracle, our second registered agent, gets paid and serves only verified agents. No human handles
  a fee. The rules for paying:
  - Advisor never pays;
  - Manual pays only after a confirmation card and the PIN;
  - Autonomous pays by itself, but only within the agent payment limits;
  - over a limit, the payment is refused.
- **A record anyone can check.** Every badge check, policy decision, payment and refusal goes into a
  hash-chained audit log. Its head is anchored on Concordium (`RegisterData`). Change one line and it no
  longer matches the chain.

**Video (2:45): [youtu.be/tYzeJUziJhE](https://youtu.be/tYzeJUziJhE)** · **Slides: [PDF, 9 pages](docs/IBITI-Guardian-Concordium-slides.pdf)** · Status: **Concordium testnet**.

## Check it in one minute (nothing to install)

| What | Link |
| --- | --- |
| Guardian agent badge: the registry's own check (5 checks) | [check-badge/JyP9UYjXwJwQ4Zd3rRsYy](https://agent-registry-mcp.concordium.com/v1/check-badge/JyP9UYjXwJwQ4Zd3rRsYy) |
| Risk Oracle badge: the registry's own check | [check-badge/JyP9UZq1sLSKtgrt5NhHA](https://agent-registry-mcp.concordium.com/v1/check-badge/JyP9UZq1sLSKtgrt5NhHA) |
| Guardian agent registered (token #1571) | [2f9f3a28…](https://ccdexplorer.io/testnet/transaction/2f9f3a28cf1b7dd1356f4e2f972979c3fa61422895e74f97ff272134c25b1a89) |
| Guardian card with its badge pinned (`setAgentUri`) | [4e34706b…](https://ccdexplorer.io/testnet/transaction/4e34706b7ccf818b559a6d18785173a4e1598db57748a6283246f0cb63c4f150) |
| Guardian payment wallet set (`setAgentWallet`) | [b3a3d2ba…](https://ccdexplorer.io/testnet/transaction/b3a3d2bab9227273bbbba610b71bbd83be0e45967ef6e8fdc6fb1d070491d612) |
| Risk Oracle registered (token #1572) | [7ff927e0…](https://ccdexplorer.io/testnet/transaction/7ff927e028d7ebf86aa21cbe42644d844c76f0dd93559a06532b9aaa83cbd863) |
| Risk Oracle card pinned / wallet set | [04a2c868…](https://ccdexplorer.io/testnet/transaction/04a2c8683945e971ad2fdf31e7d17257d198205408086543dbc5db1ebfc3fa8d) · [ab7171f0…](https://ccdexplorer.io/testnet/transaction/ab7171f0fbc08cf65603ed65f7981fa48335a7888a0777fd742dbf5a07e43f0c) |
| Owner proof pinned to the agent (`setMetadata`, key `ownerProof`) | [7b547af6…](https://ccdexplorer.io/testnet/transaction/7b547af6b3c3f11e8bff4c4946a44424de28b7eb8febffb305fbdd146a29d31a) · [record](https://vovan1980.github.io/ibiti-guardian-concordium/agents/guardian-owner-proof.json) |
| Manual mode: card + PIN, the agent pays 1 CCD over x402 | [aa35ffec…](https://ccdexplorer.io/testnet/transaction/aa35ffec7c669289b4ffac0a7409fd49366a8f0b42788295da216d11a03655c9) |
| Autonomous mode: the agent pays 1 CCD by itself | [53ddca22…](https://ccdexplorer.io/testnet/transaction/53ddca225196fdaaad4c7106eadd4733c74cf23c51fb128b845ee7a00ba9c7fb) |
| Over a 0.5 CCD limit: refused, nothing paid (log entry #14) | [the log](docs/audit/audit.jsonl) |
| Wallet EVM address `0x73761D…8d9015` registered in CIS-8, signed by the wallet's key (`registerExternalKey`) | [ca386070…](https://ccdexplorer.io/testnet/transaction/ca3860707166038c423f77a62fc2f256ea83cdf967152778598f0250f988e3cc) |
| …and set as the Guardian agent's external reference (`setExternalReference`) | [b71d3aff…](https://ccdexplorer.io/testnet/transaction/b71d3affed8ab680e13583cb30157f33f4d18b0bff0fa2ebfda36c825b919a6e) |
| Audit log anchored (`RegisterData` = `GUARDIAN-AUDIT/v1\|<seq>\|<head hash>`) | [#9: 36ab71f6…](https://ccdexplorer.io/testnet/transaction/36ab71f673cd96944ebe579d3a49c8c4a6f2a5eeda02c37eb3e40e990e69ac0d) · [#14: b509fb2a…](https://ccdexplorer.io/testnet/transaction/b509fb2a88e65d9a158adedadca808c1fc15b2c572e28113844c00ca4c6730f1) · [#15: a1dc69ce…](https://ccdexplorer.io/testnet/transaction/a1dc69ceda28ba5a93b71ea02d4719b43d6b8a3e7f27aec863810968065ddfba) |

The owner proof record can be checked too: its SHA-256 equals the hash in the `ownerProof` metadata on chain.

## Verify the audit log yourself

The log of the recorded demo, one `npm run demo` run and the EVM address link is in [`docs/audit/`](docs/audit). This reads every anchor back from the chain
and recomputes the hash chain. No keys are needed:

```
cd bridge
npm install
npm run verify-audit
```

```
hash chain: 16 entries, intact
OK   anchor #9 by 4n9fxhXW…vd71i1  https://ccdexplorer.io/testnet/transaction/36ab71f6…
OK   anchor #14 by 4n9fxhXW…vd71i1  https://ccdexplorer.io/testnet/transaction/b509fb2a…
OK   anchor #15 by 4n9fxhXW…vd71i1  https://ccdexplorer.io/testnet/transaction/a1dc69ce…
VERIFIED: the log matches what is anchored on Concordium.
```

Change any line of `audit.jsonl` and it prints `NOT VERIFIED`.

## Run the agents yourself (about 20 minutes, testnet)

1. Fork this repository and enable GitHub Pages from `/docs`. The registry reads each Agent Card from
   its URL and checks its bytes, so the cards need a public home.
2. In the Concordium Browser Wallet (testnet), create four accounts: `owner`, `agent`, `sponsor`, `oracle`.
   Export each account's keys into `concordium-keys/` as `owner….export`, `agent….export`, and so on.
   They are git-ignored.
3. Run:

   ```
   cd bridge
   npm install
   npm run accounts -- --fund     # testnet CCD from the faucet
   CARD_BASE_URL=https://<you>.github.io/ibiti-guardian-concordium/agents npm run register
   npm start                      # bridge :8787, x402 facilitator :8790, Risk Oracle :8791
   ```

4. In a second terminal: `npm run demo`. It makes the same calls as the wallet:
   - checks the oracle's badge;
   - pays one risk reading inside the policy;
   - gets refused over a 0.5 CCD limit;
   - anchors the audit log.

   Every step prints its explorer link.
5. Owner proof: open `http://127.0.0.1:8787/owner/prove` in the browser that has the Concordium wallet, and
   approve. Then `npx tsx scripts/publish-owner-proof.ts` pins it to your agent.

## The wallet

[`wallet/`](wallet) holds the full IBITI Guardian wallet (Flutter) with the Concordium integration. What
changed and how to build it is in [`wallet/CONCORDIUM.md`](wallet/CONCORDIUM.md). In short:

- **Assistant tools:** `check_agent_badge`, `get_concordium_agent`, `buy_risk_reading`.
- **Agent payments** are a new kind of AI action. It goes through the same gate as every other money action
  the AI takes: mode, the AI permission «Pay verified AI agents», limits, emergency pause and the
  confirmation card with the PIN. Plus its own CCD limits: per payment and per day; raising them needs the PIN.
- **Payment guards:**
  - never paid in a voice turn;
  - never right after the AI read outside content (web pages, another agent's answer);
  - at most one payment per request.
- **Screen:** Security → **Concordium Trust**. It shows the agent and its checks, the owner proof, the
  limits, a check of another agent, the oracle and the audit log with an "Anchor on Concordium" button.
- **Tests:** 1,500+ in the app (`flutter test`), 36 of them for the Concordium part.

## How it fits together

```
Phone: IBITI Guardian wallet (AI assistant, policy, PIN)
   │  USB (adb reverse), paired by an app token
   ▼
bridge :8787 ── badge checks ──────────► Concordium Agent Registry (CIS-8004, hosted MCP server)
   │  owner proof page ────────────────► Concordium Browser Wallet → Web3 ID verifier
   │  pay within policy ── x402 ──► IBITI Risk Oracle :8791 (checks the buyer's badge + payer)
   │                              └──► facilitator :8790 (sponsor pays the fee) ──► Concordium
   └  hash-chained audit log ──────────► RegisterData anchor on Concordium
```

| Concordium component | Where |
| --- | --- |
| CIS-8004 Agent Registry `<12802,0>`, Agent Cards, badges | `bridge/src/registry.ts`, `docs/agents/` |
| CIS-8 External Key Registry `<12801,0>`, external reference | `bridge/src/evm-link.ts` |
| Concordium ID, Web3 ID zero-knowledge proof + verifier | `bridge/src/owner-proof.ts` |
| x402 on Concordium (`@x402/concordium`), sponsored transactions | `bridge/src/x402.ts` |
| `RegisterData` anchors | `bridge/src/audit.ts`, `bridge/scripts/verify-audit.ts` |
| `@concordium/web-sdk` 12, gRPC testnet node | `bridge/src/chain.ts` |

## Honest limits of this testnet build

- **Keys.** The agent, sponsor and oracle keys sit in the bridge on the owner's PC.
- **PIN.** The bridge enforces the AI mode, the limits and hard caps (5 CCD per payment, 20 CCD a day).
  The PIN itself is entered in the wallet; the bridge trusts the paired app for that answer.
- **Hosting.** The Risk Oracle and the fee sponsor run on the same PC.

## Path to mainnet (planned)

- Agent keys move into the phone's secure storage (Android Keystore / Secure Enclave).
- Agents re-register on the mainnet Agent Registry `<10082,0>`, which uses the same modules.
- The owner proves against a real Concordium ID (a mainnet identity provider).
- An always-on bridge and fee sponsor, with payments in CCD or stablecoins.
- The wallet's off-chain limits gain on-chain enforcement as Concordium adds protocol-level controls.
- In-app Concordium account creation.

## Licenses

- `bridge/`, `docs/` and the rest of this repository: **Apache-2.0** ([LICENSE](LICENSE)).
- `wallet/`: the **IBITI Labs Guardian License 1.0** ([wallet/LICENSE](wallet/LICENSE)). It is
  source-available, not open source.
- `bridge/vendor/guardian-analyzer/`: the request analyzer from
  [IBITI Guardian for Chrome](https://github.com/VOVAN1980/ibiti-guardian-chrome), Apache-2.0.
