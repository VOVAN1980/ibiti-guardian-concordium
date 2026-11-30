Put the Concordium testnet key exports here (Concordium Wallet for Web -> account -> Export private key).
Name the files by role so the bridge finds them:
  owner.export    - the owner (you; owns the Guardian agent)
  agent.export    - the Guardian agent's payment wallet
  sponsor.export  - pays network fees for agent payments (x402 facilitator)
  oracle.export   - the IBITI Risk Oracle (a second agent that sells risk readings)
These are TESTNET keys only. This folder is never committed to git. Never paste keys into chat.
