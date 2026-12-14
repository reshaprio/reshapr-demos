# Demo 11: Kafka to MCP Events

Exposes a Kafka topic of orders to an MCP client with MCP Events, from one AsyncAPI 3.0 contract. Requires reShapr 1.3.0 or later. Tested with reShapr 1.3.0 on Docker.

What it shows:

- The `send` operation of the contract becomes an MCP event type, `orderCreated` (named after its channel). The `receive` operation becomes a tool, `createOrder`.
- The backend filter `filter=json:$.org==foobar` keeps only the orders of one organization.
- `createOrder` publishes a command to Kafka. A fake order service answers it with a new `orderCreated` event.
- A client that saved its cursor gets back the orders it missed.

The explainer [MCP Events](https://reshapr.io/docs/explanations/mcp-events/) covers the delivery modes (poll, push, webhook) and the cursor. The how-to [Expose Kafka events to an MCP client](https://reshapr.io/docs/how-to-guides/expose-kafka-events/) covers push, Resource subscriptions and signed webhooks, which this demo does not run.

## Prerequisites

- Docker. This demo adds a Redpanda broker (Kafka API) to the reShapr Docker Compose stack, so it does not run on Podman or apple/container as is.
- The reShapr CLI 1.3.0 or later (Demo 00), Node.js for `npx`, and `jq`.
- A reShapr stack with no `Orders Events API` 1.0.0 Service yet: the demo imports it. On Docker the stack keeps its database between runs (`~/tmp/reshapr-data`), so to run the demo again, delete the Service first: `reshapr service list`, then `reshapr service delete <id>`. A re-import would reuse the existing plan and return a masked key; the demo checks this and stops with the command to run.

## Run

The demo starts the stack itself: `reshapr run -e docker -f ./demos/11-kafka-mcp-events/resources/compose-redpanda.yml`. If reShapr already runs on Docker, the same command only adds Redpanda. It pauses between steps: press Enter to continue.

```sh
./demos/11-kafka-mcp-events/demo.sh
```

Or use the npm alias from the repository root:

```sh
npm run demo:11
```

Stop everything, Redpanda included, with `npm run demo:stop` (or `reshapr stop`).

## How the runtime reaches the broker

`resources/compose-redpanda.yml` is merged into the reShapr Compose project with `reshapr run -f` (reShapr 1.3.0). Redpanda and the reShapr runtime share the project network, so the backend endpoint uses the service name, `kafka://redpanda:9092`, and the broker advertises the same name. No IP address to look up.

## Files

- `resources/orders-asyncapi.yaml`: the orders contract (from the reShapr `1.3.0` tag, `dev/mcp-events/`).
- `resources/compose-redpanda.yml`: the Redpanda service merged into the reShapr stack.
- `resources/fake-shop.sh`: publishes an order every few seconds, alternating `foobar` and `acme`. Use it in a second terminal to show live events.
- `resources/fake-order-service.sh`: reads `createOrder` commands and answers with an `orderCreated` event. The demo starts it in the background.

The scripts run `rpk` inside the Redpanda container: no local Kafka tools needed.

## Notes

- The demo uses the [MCPJam CLI](https://github.com/MCPJam/inspector) (`@mcpjam/cli`, pinned to 7.2.0; override with `MCPJAM_CLI_VERSION`) for `events list`, `events poll` and `tools call`.
- The Exposition key is written to a private temporary file and removed when the demo exits. It is sent in the `x-reshapr-key` header and never printed.
- MCP Events is in Beta. Check your MCP client supports it before you use it outside this demo.
- Replay goes back only as far as Kafka keeps its records. A cursor is a bookmark, not an exactly-once promise.
