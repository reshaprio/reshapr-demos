#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../scripts/lib/demo-env.sh"

require_reshapr_cli

DEMO_DIR="./demos/11-kafka-mcp-events"
REDPANDA_CONTAINER="${REDPANDA_CONTAINER:-reshapr-demo-redpanda}"
export REDPANDA_CONTAINER
MCPJAM="npx -y @mcpjam/cli@${MCPJAM_CLI_VERSION:-7.2.0}"
MCP_URL="${RESHAPR_MCP_URL}/mcp/reshapr/orders-events-api-1-0-0-default"
BACKEND='kafka://redpanda:9092?filter=json:$.org==foobar'

# The import result holds the Exposition key: keep it in a private temp file, removed on exit.
IMPORT_JSON="$(mktemp)"
PAGE_JSON="$(mktemp)"
chmod 600 "${IMPORT_JSON}"
ORDER_SERVICE_PID=""
cleanup() {
  rm -f "${IMPORT_JSON}" "${PAGE_JSON}"
  if [[ -n "${ORDER_SERVICE_PID}" ]]; then
    # Stop the script and its pipeline; its exit trap then stops the consumer inside the Redpanda container.
    kill "${ORDER_SERVICE_PID}" 2>/dev/null || true
    pkill -TERM -P "${ORDER_SERVICE_PID}" 2>/dev/null || true
    wait "${ORDER_SERVICE_PID}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

if ! command -v docker >/dev/null 2>&1; then
  echo "Demo 11 needs Docker: Redpanda joins the reShapr Docker Compose stack." >&2
  exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "Demo 11 needs jq to read cursors and the import result." >&2
  exit 1
fi

rpk() { docker exec -i "${REDPANDA_CONTAINER}" rpk "$@"; }

wait_for_redpanda() {
  local deadline=$((SECONDS + 90))
  until rpk cluster health 2>/dev/null | grep -q 'Healthy:.*true'; do
    if (( SECONDS > deadline )); then
      echo "Redpanda did not become healthy in 90 seconds." >&2
      exit 1
    fi
    sleep 2
  done
}

wait_for_reshapr() {
  local deadline=$((SECONDS + 120))
  until curl -fsS "${RESHAPR_URL%/}/q/health/ready" >/dev/null 2>&1 \
    && curl -fsS "${RESHAPR_MCP_URL%/}/q/health/ready" >/dev/null 2>&1; do
    if (( SECONDS > deadline )); then
      echo "reShapr is not ready at ${RESHAPR_URL} and ${RESHAPR_MCP_URL}." >&2
      exit 1
    fi
    sleep 2
  done
}

# MCPJam CLI with the Exposition key. Kept in a function so the key is never printed.
KEY=""
jam() {
  ${MCPJAM} "$@" --url "${MCP_URL}" --header "x-reshapr-key: ${KEY}"
}

# The runtime takes a few seconds to accept a new Exposition key after the import.
wait_for_exposition() {
  local deadline=$((SECONDS + 60))
  until jam events list --quiet 2>/dev/null | jq -e '.events' >/dev/null 2>&1; do
    if (( SECONDS > deadline )); then
      echo "The Exposition did not answer on ${MCP_URL} in 60 seconds." >&2
      exit 1
    fi
    sleep 2
  done
}

poll() { # event cursor -> JSON result of one events/poll
  local cursor_args=()
  [[ -n "${2:-}" ]] && cursor_args=(--cursor "$2")
  jam events poll "$1" "${cursor_args[@]}" --format json --quiet
}

show_events() { # reads a poll result on stdin
  jq -c '(.result // .) | .events[] | .data // .payload'
}

produce() { # topic json
  printf '%s\n' "$2" | rpk topic produce "$1" >/dev/null
  echo "-> $2"
}

clear

p "Demo #11 Kafka to MCP Events - an agent reacts to orders in Kafka (reShapr 1.3.0+)"
echo
p "Start reShapr with Docker, plus a Redpanda broker (Kafka API) in the same Compose stack."
pei "reshapr run -e docker -f ${DEMO_DIR}/resources/compose-redpanda.yml"
wait_for_reshapr
wait_for_redpanda
pei "docker exec ${REDPANDA_CONTAINER} rpk topic create orders.created orders.commands.create -p 1 -r 1 || true"
echo
pei "reshapr login -u admin -p ${RESHAPR_PASSWORD} -s ${RESHAPR_URL}"
echo
# A re-import reuses the existing Configuration Plan and returns a masked key, so start from no Service.
EXISTING_SERVICE_ID="$(reshapr service list -o json \
  | jq -r '.[] | select(.name == "Orders Events API" and .version == "1.0.0") | .id')"
if [[ -n "${EXISTING_SERVICE_ID}" ]]; then
  echo "The Orders Events API 1.0.0 Service already exists (ID ${EXISTING_SERVICE_ID}), from an earlier run." >&2
  echo "A new import would reuse its plan and return no usable key. Delete it, then run the demo again:" >&2
  echo "  reshapr service delete ${EXISTING_SERVICE_ID}" >&2
  exit 1
fi
p "One AsyncAPI 3.0 contract: a send operation (orders are created) and a receive operation (create an order)."
pei "show_file ${DEMO_DIR}/resources/orders-asyncapi.yaml"
wait
echo
p "Import it with a Kafka backend. The filter keeps only the orders of the foobar organization."
pei "reshapr import -f ${DEMO_DIR}/resources/orders-asyncapi.yaml --be '${BACKEND}' --apiKey -o json > \"\${IMPORT_JSON}\""
jq '{service: (.service.name + " " + .service.version), endpoints}' "${IMPORT_JSON}"
KEY="$(jq -r '.configurationPlan.apiKey' "${IMPORT_JSON}")"
if [[ -z "${KEY}" || "${KEY}" == "null" || "${KEY}" == *"*"* ]]; then
  echo "The import did not return a usable Exposition key (it reused an existing Configuration Plan)." >&2
  echo "Delete the Orders Events API 1.0.0 Service and run the demo again." >&2
  exit 1
fi
p "The Exposition key stays in a private temp file: the next commands send it in the x-reshapr-key header."
wait_for_exposition
wait
echo
p "The send operation is now an MCP event type named after its channel, orderCreated."
pei "${MCPJAM} events list --quiet --url ${MCP_URL} --header \"x-reshapr-key: \$KEY\" | jq '.events[] | {name, delivery, filters: (.inputSchema.properties | keys)}'"
wait
echo
p "Take a cursor first: a poll without a cursor starts at the end of the topic."
CURSOR="$(poll orderCreated | jq -er '(.result // .) | .cursor')"
SAVED_CURSOR="${CURSOR}"
echo "cursor: ${CURSOR}"
echo
p "The shop sends one order for acme and one for foobar."
produce orders.created '{"orderId":"ORD-0001","org":"acme","customerId":"cust-1","amount":12}'
produce orders.created '{"orderId":"ORD-0002","org":"foobar","customerId":"cust-2","amount":42}'
echo
pei "${MCPJAM} events poll orderCreated --cursor \"\$CURSOR\" --format json --quiet --url ${MCP_URL} --header \"x-reshapr-key: \$KEY\" | tee \"\${PAGE_JSON}\" | jq -c '.events[].data'"
PAGE="$(cat "${PAGE_JSON}")"
CURSOR="$(jq -er '(.result // .) | .cursor' <<<"${PAGE}")"
p "Only the foobar order arrives."
wait
echo
p "The agent can also act: the receive operation is the createOrder tool. An order service answers the command."
bash "${DEMO_DIR}/resources/fake-order-service.sh" &
ORDER_SERVICE_PID=$!
sleep 3
pei "${MCPJAM} tools call --tool-name createOrder --tool-args '{\"customerId\":\"cust-7\",\"amount\":99,\"org\":\"foobar\"}' --quiet --url ${MCP_URL} --header \"x-reshapr-key: \$KEY\" | jq '.content[0].text | fromjson'"
p "The tool result says Kafka got the command, not that the order exists. The event reports the fact:"
sleep 3
PAGE="$(poll orderCreated "${CURSOR}")"
show_events <<<"${PAGE}"
wait
echo
p "Now the client stops. The shop sends more orders while nobody listens."
produce orders.created '{"orderId":"ORD-0003","org":"foobar","customerId":"cust-3","amount":18}'
produce orders.created '{"orderId":"ORD-0004","org":"acme","customerId":"cust-4","amount":30}'
produce orders.created '{"orderId":"ORD-0005","org":"foobar","customerId":"cust-5","amount":64}'
echo
p "The client comes back with the cursor it saved at the start, and gets back every foobar order it missed."
PAGE="$(poll orderCreated "${SAVED_CURSOR}")"
show_events <<<"${PAGE}"
jq -c '(.result // .) | {hasMore, truncated}' <<<"${PAGE}"
echo
p "🎉 Kafka events reach an MCP client by poll, with a filter and a cursor to resume from."
p "ℹ️ Replay goes back only as far as Kafka keeps its records. A cursor is a bookmark, not an exactly-once promise."
p "ℹ️ Stop everything, Redpanda included, with: npm run demo:stop"
