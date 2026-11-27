#!/usr/bin/env bash
#
# Launch the Flask status app on a single EC2 instance.
#
#   AWS_REGION=us-east-1 ./deploy.sh
#
# Optional:
#   NAME_PREFIX   Prefix for resource names. Defaults to flask-ec2.
#   INSTANCE_TYPE Defaults to t2.micro.
#   PROJECT       Project tag. Defaults to flask-app-on-amazon-ec2.
#   ENVIRONMENT   Environment tag. Defaults to demo.
#   CREATE_KEY    Set to 0 to launch without an SSH key pair.
#
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
NAME_PREFIX="${NAME_PREFIX:-flask-ec2}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t2.micro}"
PROJECT="${PROJECT:-flask-app-on-amazon-ec2}"
ENVIRONMENT="${ENVIRONMENT:-demo}"
CREATE_KEY="${CREATE_KEY:-1}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
trap 'echo "Failed at line $LINENO" >&2' ERR

TAGS="Key=Project,Value=$PROJECT Key=ManagedBy,Value=opencode Key=Environment,Value=$ENVIRONMENT"

say "Region $REGION, instance type $INSTANCE_TYPE"

# 1. Ubuntu 22.04, from Canonical's own account.
say "Resolving the latest Ubuntu 22.04 AMI"
AMI_ID=$(aws ec2 describe-images \
  --region "$REGION" \
  --owners 099720109477 \
  --filters "Name=name,Values=ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*" \
            "Name=state,Values=available" \
            "Name=architecture,Values=x86_64" \
  --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
  --output text)
echo "AMI: $AMI_ID"

# 2. Key pair, so you have a way in with SSH.
KEY_NAME="$NAME_PREFIX-key"
KEY_ARGS=()
if [ "$CREATE_KEY" = "1" ]; then
  say "Creating key pair $KEY_NAME"
  if aws ec2 describe-key-pairs --region "$REGION" --key-names "$KEY_NAME" >/dev/null 2>&1; then
    echo "Key pair already exists, reusing it. The private key is not recoverable."
  else
    aws ec2 create-key-pair \
      --region "$REGION" \
      --key-name "$KEY_NAME" \
      --key-type rsa \
      --query 'KeyMaterial' \
      --output text > "$ROOT/$KEY_NAME.pem"
    chmod 400 "$ROOT/$KEY_NAME.pem"
    echo "Private key written to $KEY_NAME.pem, keep it out of git"
  fi
  KEY_ARGS=(--key-name "$KEY_NAME")
fi

# 3. Security group. SSH is limited to your current address, HTTP is public.
say "Creating security group"
VPC_ID=$(aws ec2 describe-vpcs --region "$REGION" \
  --filters "Name=isDefault,Values=true" \
  --query 'Vpcs[0].VpcId' --output text)

SG_NAME="$NAME_PREFIX-sg"
if SG_ID=$(aws ec2 describe-security-groups --region "$REGION" \
    --filters "Name=group-name,Values=$SG_NAME" \
    --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null) && [ -n "$SG_ID" ] && [ "$SG_ID" != "None" ]; then
  echo "Security group exists: $SG_ID"
else
  SG_ID=$(aws ec2 create-security-group \
    --region "$REGION" \
    --group-name "$SG_NAME" \
    --description "HTTP access for the Flask status app" \
    --vpc-id "$VPC_ID" \
    --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=$SG_NAME},{Key=Project,Value=$PROJECT},{Key=ManagedBy,Value=opencode},{Key=Environment,Value=$ENVIRONMENT}]" \
    --query 'GroupId' --output text)
  echo "Security group created: $SG_ID"
fi

MY_IP=$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '\n')
aws ec2 authorize-security-group-ingress --region "$REGION" --group-id "$SG_ID" \
  --ip-permissions "IpProtocol=tcp,FromPort=80,ToPort=80,IpRanges=[{CidrIp=0.0.0.0/0,Description=HTTP from anywhere}]" \
  >/dev/null 2>&1 || echo "Port 80 rule already present"
aws ec2 authorize-security-group-ingress --region "$REGION" --group-id "$SG_ID" \
  --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$MY_IP/32,Description=SSH from $MY_IP}]" \
  >/dev/null 2>&1 || echo "Port 22 rule already present"

# 4. Launch. IMDSv2 is required, so metadata calls need a token, which the app
#    handles. The user data script is the same file you can paste into the console.
say "Launching instance"
INSTANCE_ID=$(aws ec2 run-instances \
  --region "$REGION" \
  --image-id "$AMI_ID" \
  --instance-type "$INSTANCE_TYPE" \
  --security-group-ids "$SG_ID" \
  "${KEY_ARGS[@]}" \
  --metadata-options "HttpTokens=required,HttpEndpoint=enabled,HttpPutResponseHopLimit=1" \
  --user-data "file://$ROOT/user-data.sh" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$NAME_PREFIX-server},{Key=Project,Value=$PROJECT},{Key=ManagedBy,Value=opencode},{Key=Environment,Value=$ENVIRONMENT}]" \
  --query 'Instances[0].InstanceId' --output text)
echo "Instance: $INSTANCE_ID"

say "Waiting for the instance to be running"
aws ec2 wait instance-running --region "$REGION" --instance-ids "$INSTANCE_ID"

PUBLIC_IP=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)

cat > "$ROOT/instance-info.txt" <<INFO
Instance ID: $INSTANCE_ID
Public IP: $PUBLIC_IP
Security Group: $SG_ID
Key Pair: $KEY_NAME.pem
Region: $REGION
URL: http://$PUBLIC_IP
INFO

say "Done"
echo "Instance ID: $INSTANCE_ID"
echo "Public IP:   $PUBLIC_IP"
echo "URL:         http://$PUBLIC_IP"
echo
echo "User data needs a minute or two. If the page is not up yet, check progress with:"
echo "  aws ec2 get-console-output --instance-ids $INSTANCE_ID --region $REGION --output text | tail -40"
echo
echo "To tear down, run ./cleanup.sh from this directory."
