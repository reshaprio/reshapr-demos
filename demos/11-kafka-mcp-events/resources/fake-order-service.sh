#!/usr/bin/env bash
# Fake order service: consumes commands from orders.commands.create (what the MCP tool "createOrder"
# publishes) and answers with an OrderCreated event on orders.created, closing the loop of the demo.
set -euo pipefail

CONTAINER="${REDPANDA_CONTAINER:-reshapr-demo-redpanda}"
PIDFILE="/tmp/fake-order-service.pid"   # inside the Redpanda container
n=0

# Stopping `docker exec` on the host does not stop the process in the container: stop the consumer there.
stop_consumer() {
  docker exec "$CONTAINER" sh -c "[ -f $PIDFILE ] && kill \$(cat $PIDFILE) 2>/dev/null; rm -f $PIDFILE" \
    >/dev/null 2>&1 || true
}
trap stop_consumer EXIT
trap 'exit 130' INT
trap 'exit 0' TERM

echo "Waiting for commands on orders.commands.create (Ctrl-C to stop)"
docker exec "$CONTAINER" sh -c "echo \$\$ > $PIDFILE; exec rpk topic consume orders.commands.create --offset end -f '%v\n'" |
while read -r command; do
  [ -z "$command" ] && continue
  n=$((n + 1))
  echo "<- command: $command"
  customer=$(echo "$command" | jq -r '.customerId // "unknown"')
  amount=$(echo "$command" | jq -r '.amount // 0')
  org=$(echo "$command" | jq -r '.org // "foobar"')
  event=$(jq -cn --arg id "$(printf 'CMD-%04d' "$n")" --arg org "$org" --arg c "$customer" --argjson a "$amount" \
    '{orderId:$id, org:$org, customerId:$c, amount:$a}')
  echo "$event" | docker exec -i "$CONTAINER" rpk topic produce orders.created >/dev/null
  echo "-> event: $event"
done
