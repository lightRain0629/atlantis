# Atlantis

Atlantis is a self-hosted personal finance app for a family: accounts in several currencies, budgets, goals, debts between people, and an AI assistant. It runs at [money.umyt.dev](https://money.umyt.dev) for the people it was built for; sign-up is by invitation.

## What it does
- **Quick capture.** Say or type "coffee 25 manat" or "borrowed 120 TMT from Batyr", and Atlantis turns it into records. The phone parses simple sentences itself, even offline; harder ones go to the server's AI. Works from the app, Siri and the share sheet.
- **People and debts.** Who owes whom, in any currency, with repayments checked against what is still open.
- **Exchange rates you set.** Manual rates for currencies without a reliable feed (TMT, USDT), and a per-transaction rate when the real one differed.
- **AI with limits.** A daily quota per family, or the family's own Gemini or OpenAI key.
- **Web, iPhone and Android,** in English and Russian.

## Documentation
- [`docs/personal/`](../docs/personal/): how the Atlantis features work (start with `capture-api.md` and `ai-routing.md`), and the [changelog](../docs/personal/changelog/en.md).
- [`docs/hosting/`](../docs/hosting/): running your own server with Docker.
- [`AGENTS.md`](../AGENTS.md): conventions for working on the code.

## License
Atlantis is free software under the [GNU Affero General Public License v3.0](../LICENSE). If you run a modified copy for other people, you must offer them its source code.
