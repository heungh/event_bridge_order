#!/bin/bash
# ============================================================
# SQS FIFO 큐 생성 스크립트 (방안 B용)
# - ivs-events-dlq.fifo: Dead Letter Queue
# - ivs-events.fifo: 메인 FIFO Queue
# ============================================================
set -euo pipefail

REGION="${AWS_REGION:-ap-northeast-2}"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo "========================================="
echo " SQS FIFO 큐 생성 (리전: ${REGION})"
echo " 계정: ${ACCOUNT_ID}"
echo "========================================="

# 1. DLQ 생성 (먼저 생성해야 메인 큐에서 참조 가능)
echo ""
echo "[1/2] DLQ 생성: ivs-events-dlq.fifo..."
DLQ_URL=$(aws sqs create-queue \
    --queue-name ivs-events-dlq.fifo \
    --attributes FifoQueue=true,MessageRetentionPeriod=1209600 \
    --region "${REGION}" \
    --query 'QueueUrl' --output text \
    --no-cli-pager)
echo "  DLQ URL: ${DLQ_URL}"

DLQ_ARN=$(aws sqs get-queue-attributes \
    --queue-url "${DLQ_URL}" \
    --attribute-names QueueArn \
    --region "${REGION}" \
    --query 'Attributes.QueueArn' --output text \
    --no-cli-pager)

# 2. 메인 FIFO 큐 생성 (RedrivePolicy 없이 먼저 생성)
echo ""
echo "[2/3] 메인 FIFO 큐 생성: ivs-events.fifo..."
QUEUE_URL=$(aws sqs create-queue \
    --queue-name ivs-events.fifo \
    --attributes \
        FifoQueue=true,ContentBasedDeduplication=false,MessageRetentionPeriod=86400,VisibilityTimeout=30,DeduplicationScope=messageGroup,FifoThroughputLimit=perMessageGroupId \
    --region "${REGION}" \
    --query 'QueueUrl' --output text \
    --no-cli-pager)
echo "  Queue URL: ${QUEUE_URL}"

# 3. RedrivePolicy 설정 (DLQ 연결) - JSON 입력 사용
echo ""
echo "[3/3] RedrivePolicy 설정 (DLQ 연결)..."
TMPFILE=$(mktemp)
cat > "${TMPFILE}" << JSONEOF
{
  "RedrivePolicy": "{\"deadLetterTargetArn\":\"${DLQ_ARN}\",\"maxReceiveCount\":\"3\"}"
}
JSONEOF
aws sqs set-queue-attributes \
    --queue-url "${QUEUE_URL}" \
    --attributes "file://${TMPFILE}" \
    --region "${REGION}" \
    --no-cli-pager
rm -f "${TMPFILE}"

echo ""
echo "SQS FIFO 큐 생성 완료!"
echo ""
echo "============================================"
echo " Lambda 코드에 아래 URL을 설정하세요:"
echo " FIFO_QUEUE_URL = ${QUEUE_URL}"
echo "============================================"
