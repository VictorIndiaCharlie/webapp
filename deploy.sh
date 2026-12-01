#!/bin/bash
set -euo pipefail

# Auto-navigate to the project root
if [ -d "terraform" ]; then
  :
elif [ -d "../terraform" ]; then
  cd ..
else
  echo "❌ Cannot find terraform/ directory. Please run from the project root."
  exit 1
fi

export AWS_REGION="eu-central-1"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
STATE_BUCKET="anagram-tfstate-${ACCOUNT_ID}"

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
terraform apply -auto-approve

echo "======================================"
echo " ✅ DEPLOYMENT SUCCESSFUL!"
echo " Waiting 3 minutes for EC2s to boot..."
echo "======================================"