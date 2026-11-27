#!/usr/bin/env bash
#
# Tear down everything deploy.sh created.
#
#   ./cleanup.sh
#
# Reads instance-info.txt, terminates the instance, waits for it to be gone,
# then removes the security group and key pair. There is no undo.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFO="$ROOT/instance-info.txt"
REGION="${AWS_REGION:-us-east-1}"

if [ ! -f "$INFO" ]; then
  echo "No instance-info.txt found. Nothing to clean up, or it was written elsewhere." >&2
  exit 1
fi

INSTANCE_ID=$(awk -F': ' '/^Instance ID:/ {print $2}' "$INFO")
SG_ID=$(awk -F': ' '/^Security Group:/ {print $2}' "$INFO")
KEY_FILE=$(awk -F': ' '/^Key Pair:/ {print $2}' "$INFO")

echo "This will permanently remove:"
echo "  instance:       $INSTANCE_ID"
echo "  security group: $SG_ID"
echo "  key pair:       ${KEY_FILE%.pem}"
echo
read -r -p "Type the instance id to confirm: " ANSWER
[ "$ANSWER" = "$INSTANCE_ID" ] || { echo "Aborted."; exit 1; }

echo "Terminating instance"
aws ec2 terminate-instances --region "$REGION" --instance-ids "$INSTANCE_ID" >/dev/null
aws ec2 wait instance-terminated --region "$REGION" --instance-ids "$INSTANCE_ID"

echo "Deleting security group"
# The group stays attached to the terminated instance for a short while.
for attempt in 1 2 3 4 5 6; do
  if aws ec2 delete-security-group --region "$REGION" --group-id "$SG_ID" 2>/dev/null; then
    echo "Security group deleted"
    break
  fi
  echo "  still attached, retrying in 10s ($attempt of 6)"
  sleep 10
done

echo "Deleting key pair"
aws ec2 delete-key-pair --region "$REGION" --key-name "${KEY_FILE%.pem}" 2>/dev/null || true

rm -f "$ROOT/$KEY_FILE" "$INFO"

echo "Cleanup complete"
