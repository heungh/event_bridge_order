#!/bin/bash
# ============================================================
# 리소스 전체 삭제 스크립트 (테스트 후 정리용)
# ============================================================
set -uo pipefail

REGION="${AWS_REGION:-ap-northeast-2}"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo "========================================="
echo " 전체 리소스 삭제 (리전: ${REGION})"
echo "========================================="
echo ""
read -p "정말 모든 리소스를 삭제하시겠습니까? (yes/no): " CONFIRM
if [ "${CONFIRM}" != "yes" ]; then
    echo "취소되었습니다."
    exit 0
fi

echo ""
echo "[1/5] EventBridge 규칙 삭제..."
aws events remove-targets --rule ivs-state-machine-rule --ids state-machine-target --region "${REGION}" --no-cli-pager 2>/dev/null || true
aws events delete-rule --name ivs-state-machine-rule --region "${REGION}" --no-cli-pager 2>/dev/null || true
aws events remove-targets --rule ivs-event-receive-rule --ids event-receive-target --region "${REGION}" --no-cli-pager 2>/dev/null || true
aws events delete-rule --name ivs-event-receive-rule --region "${REGION}" --no-cli-pager 2>/dev/null || true

echo "[2/5] Lambda 함수 삭제..."
aws lambda delete-function --function-name ivs-state-machine --region "${REGION}" --no-cli-pager 2>/dev/null || true
aws lambda delete-function --function-name ivs-event-receive --region "${REGION}" --no-cli-pager 2>/dev/null || true
aws lambda delete-function --function-name ivs-event-flush --region "${REGION}" --no-cli-pager 2>/dev/null || true

echo "[3/5] SQS 큐 삭제..."
aws sqs delete-queue --queue-url "https://sqs.${REGION}.amazonaws.com/${ACCOUNT_ID}/ivs-events.fifo" --region "${REGION}" --no-cli-pager 2>/dev/null || true
aws sqs delete-queue --queue-url "https://sqs.${REGION}.amazonaws.com/${ACCOUNT_ID}/ivs-events-dlq.fifo" --region "${REGION}" --no-cli-pager 2>/dev/null || true

echo "[4/5] DynamoDB 테이블 삭제..."
aws dynamodb delete-table --table-name ivs-participant-state --region "${REGION}" --no-cli-pager 2>/dev/null || true
aws dynamodb delete-table --table-name ivs-event-buffer --region "${REGION}" --no-cli-pager 2>/dev/null || true

echo "[5/5] IAM 역할 삭제..."
aws iam delete-role-policy --role-name ivs-event-lambda-role --policy-name ivs-event-lambda-permissions 2>/dev/null || true
aws iam detach-role-policy --role-name ivs-event-lambda-role --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole 2>/dev/null || true
aws iam delete-role --role-name ivs-event-lambda-role 2>/dev/null || true
aws iam delete-role-policy --role-name ivs-scheduler-role --policy-name invoke-flush-lambda 2>/dev/null || true
aws iam delete-role --role-name ivs-scheduler-role 2>/dev/null || true

echo ""
echo "전체 리소스 삭제 완료!"
