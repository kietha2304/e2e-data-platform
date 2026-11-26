#!/usr/bin/env bash
# Print the last N messages of a Kafka topic, then keep following it.
# Usage: kafka-tail.sh <topic> [N] [extra kafka-console-consumer options]
set -euo pipefail

topic="$1"
count="${2:-5}"
shift 2 || shift $#

kafka() { docker exec edp-kafka-1 "/opt/kafka/bin/$1" --bootstrap-server localhost:9092 "${@:2}"; }

# CDC topics have a single partition, so "the end" is one number.
end=$(kafka kafka-get-offsets.sh --topic "$topic" | awk -F: '{print $3}')
start=$(( end > count ? end - count : 0 ))

echo "$topic holds $end message(s). Showing from offset $start; Ctrl-C to stop."
kafka kafka-console-consumer.sh --topic "$topic" --partition 0 --offset "$start" \
  --formatter-property print.offset=true --formatter-property print.key=true "$@"
