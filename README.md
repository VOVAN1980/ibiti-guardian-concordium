# IBITI Guardian — an accountable wallet agent on Concordium

IBITI Guardian is a non-custodial crypto wallet with a voice and text AI assistant. The assistant prepares wallet
actions only inside the owner's policy: per-payment and daily limits, allowed actions, a PIN and three modes
(Advisor, Manual, Autonomous). This repository makes that agent **accountable on Concordium**:

- **Registered agent** — the Guardian agent has a CIS-8004 Agent Registry entry and an Agent Card that carries the
  *Verified by Concordium* badge; the card's SHA-256 is pinned on chain.
- **A verified human behind it** — the owner proves "18 or older, not from a sanctioned country" with a
  zero-knowledge proof from a Concordium ID; nothing personal is revealed or stored.
- **Pays only within the rules** — the agent buys services from other agents over **x402** with sponsored fees,
  and only when the owner's policy allows it. Before paying, it checks the other agent's badge.
- **A second agent sells to verified agents only** — the *IBITI Risk Oracle* reads wallet requests (approvals,
  permits, transfers) and serves only agents with a valid badge whose badge wallet is the payer.
- **A record of what it did** — every badge check, policy decision and payment goes into a hash-chained log whose
  head is anchored on Concordium (`RegisterData`), in the spirit of EU AI Act record keeping (Art. 12).

Status: hackathon build on **Concordium testnet**.

## Repository

| Path | What it is |
| --- | --- |
| `bridge/` | Node/TypeScript service the wallet talks to: Agent Registry (via Concordium's hosted MCP server), owner proof, x402 facilitator, the Risk Oracle, the audit log. |
| `bridge/vendor/guardian-analyzer/` | The wallet-request analyzer from [IBITI Guardian for Chrome](https://github.com/VOVAN1980/ibiti-guardian-chrome) (Apache-2.0). |
| `docs/agents/` | The Agent Cards, served by GitHub Pages byte for byte. |

## Run

```
cd bridge
npm install
npm run status      # node and registry reachable
npm run register    # register both agents, add badges, set agent wallets
npm start           # bridge :8787, facilitator :8790, oracle :8791
```

Testnet key exports go into `concordium-keys/` (`owner`, `agent`, `sponsor`, `oracle`); they are never committed.

## License

Apache-2.0. The IBITI Guardian wallet app itself is in [VOVAN1980/ibiti-guardian](https://github.com/VOVAN1980/ibiti-guardian) under its own license.
