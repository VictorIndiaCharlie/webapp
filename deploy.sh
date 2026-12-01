#!/bin/bash
set -euo pipefail

# Auto-navigate to the project root
if [ -d "terraform" ]; then
  : # already in root
elif [ -d "../terraform" ]; then
  cd ..
else
  echo "❌ Cannot find terraform/ directory. Please run from the project root."
  exit 1
fi

export AWS_REGION="eu-central-1"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
STATE_BUCKET="anagram-tfstate-${ACCOUNT_ID}"

# Compute the hash of your source code so Terraform knows when to recreate EC2s
CODE_HASH=$(find backend frontend nginx -type f -not -path '*/node_modules/*' \
  | sort | xargs sha256sum | sha256sum | awk '{print $1}')

echo "======================================"
echo " 🚀 STARTING LOCAL DEPLOYMENT"
echo "======================================"

# 1. Ensure State Bucket Exists
echo "▶ 1. Checking Terraform State Bucket..."
aws s3api head-bucket --bucket "$STATE_BUCKET" 2>/dev/null || \
  aws s3api create-bucket --bucket "$STATE_BUCKET" --region $AWS_REGION --create-bucket-configuration LocationConstraint=$AWS_REGION 2>/dev/null || true

# 2. Run Terraform (It will build, push, and provision everything)
echo "▶ 2. Running Terraform Apply..."
cd terraform
terraform init -reconfigure -backend-config="bucket=$STATE_BUCKET"

# Terraform uses the Docker Provider to build/push images, then launches the EC2s
terraform apply -auto-approve -var "code_hash=${CODE_HASH}"

echo "======================================"
echo " ✅ DEPLOYMENT SUCCESSFUL!"
echo " Waiting 3 minutes for EC2s to boot..."
echo "======================================"