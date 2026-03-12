#!/bin/bash
# ============================================================
# IAM 역할 생성 스크립트
# - Lambda 실행 역할 (DynamoDB, SQS, Scheduler 권한)
# - EventBridge Scheduler 실행 역할
# ============================================================
set -euo pipefail

REGION="${AWS_REGION:-ap-northeast-2}"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo "========================================="
echo " IAM 역할 생성 (계정: ${ACCOUNT_ID})"
echo "========================================="

# 1. Lambda 실행 역할
echo ""
echo "[1/4] Lambda 실행 역할 생성: ivs-event-lambda-role..."
aws iam create-role \
    --role-name ivs-event-lambda-role \
    --assume-role-policy-document '{
        "Version": "2012-10-17",
        "Statement": [{
            "Effect": "Allow",
            "Principal": {"Service": "lambda.amazonaws.com"},
            "Action": "sts:AssumeRole"
        }]
    }' \
    --no-cli-pager

echo "[2/4] Lambda 역할에 정책 연결..."
# 기본 Lambda 실행 정책
aws iam attach-role-policy \
    --role-name ivs-event-lambda-role \
    --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole \
    --no-cli-pager

# DynamoDB + SQS + Scheduler 인라인 정책
aws iam put-role-policy \
    --role-name ivs-event-lambda-role \
    --policy-name ivs-event-lambda-permissions \
    --policy-document "{
        \"Version\": \"2012-10-17\",
        \"Statement\": [
            {
                \"Effect\": \"Allow\",
                \"Action\": [
                    \"dynamodb:GetItem\",
                    \"dynamodb:PutItem\",
                    \"dynamodb:UpdateItem\",
                    \"dynamodb:Query\"
                ],
                \"Resource\": [
                    \"arn:aws:dynamodb:${REGION}:${ACCOUNT_ID}:table/ivs-participant-state\",
                    \"arn:aws:dynamodb:${REGION}:${ACCOUNT_ID}:table/ivs-event-buffer\"
                ]
            },
            {
                \"Effect\": \"Allow\",
                \"Action\": [
                    \"sqs:SendMessage\"
                ],
                \"Resource\": \"arn:aws:sqs:${REGION}:${ACCOUNT_ID}:ivs-events.fifo\"
            },
            {
                \"Effect\": \"Allow\",
                \"Action\": [
                    \"scheduler:CreateSchedule\",
                    \"scheduler:DeleteSchedule\"
                ],
                \"Resource\": \"arn:aws:scheduler:${REGION}:${ACCOUNT_ID}:schedule/default/*\"
            },
            {
                \"Effect\": \"Allow\",
                \"Action\": \"iam:PassRole\",
                \"Resource\": \"arn:aws:iam::${ACCOUNT_ID}:role/ivs-scheduler-role\"
            }
        ]
    }" \
    --no-cli-pager

# 2. EventBridge Scheduler 실행 역할
echo ""
echo "[3/4] Scheduler 실행 역할 생성: ivs-scheduler-role..."
aws iam create-role \
    --role-name ivs-scheduler-role \
    --assume-role-policy-document '{
        "Version": "2012-10-17",
        "Statement": [{
            "Effect": "Allow",
            "Principal": {"Service": "scheduler.amazonaws.com"},
            "Action": "sts:AssumeRole"
        }]
    }' \
    --no-cli-pager

echo "[4/4] Scheduler 역할에 Lambda 호출 권한 연결..."
aws iam put-role-policy \
    --role-name ivs-scheduler-role \
    --policy-name invoke-flush-lambda \
    --policy-document "{
        \"Version\": \"2012-10-17\",
        \"Statement\": [{
            \"Effect\": \"Allow\",
            \"Action\": \"lambda:InvokeFunction\",
            \"Resource\": \"arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:ivs-event-flush\"
        }]
    }" \
    --no-cli-pager

echo ""
echo "IAM 역할 생성 완료!"
echo ""
echo "Lambda Role ARN:     arn:aws:iam::${ACCOUNT_ID}:role/ivs-event-lambda-role"
echo "Scheduler Role ARN:  arn:aws:iam::${ACCOUNT_ID}:role/ivs-scheduler-role"
