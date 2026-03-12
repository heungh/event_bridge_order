#!/bin/bash
# ============================================================
# DynamoDB 테이블 생성 스크립트
# - ivs-participant-state: 방안 A (상태 머신) 용
# - ivs-event-buffer: 방안 B (버퍼 정렬) 용
# ============================================================
set -euo pipefail

REGION="${AWS_REGION:-ap-northeast-2}"

echo "========================================="
echo " DynamoDB 테이블 생성 (리전: ${REGION})"
echo "========================================="

# 1. ivs-participant-state 테이블 (방안 A)
echo ""
echo "[1/4] ivs-participant-state 테이블 생성..."
aws dynamodb create-table \
    --table-name ivs-participant-state \
    --attribute-definitions \
        AttributeName=session_id,AttributeType=S \
        AttributeName=participant_id,AttributeType=S \
    --key-schema \
        AttributeName=session_id,KeyType=HASH \
        AttributeName=participant_id,KeyType=RANGE \
    --billing-mode PAY_PER_REQUEST \
    --region "${REGION}" \
    --no-cli-pager

echo "[2/4] ivs-participant-state TTL 활성화..."
aws dynamodb wait table-exists --table-name ivs-participant-state --region "${REGION}"
aws dynamodb update-time-to-live \
    --table-name ivs-participant-state \
    --time-to-live-specification "Enabled=true,AttributeName=ttl" \
    --region "${REGION}" \
    --no-cli-pager

# 2. ivs-event-buffer 테이블 (방안 B)
echo ""
echo "[3/4] ivs-event-buffer 테이블 생성..."
aws dynamodb create-table \
    --table-name ivs-event-buffer \
    --attribute-definitions \
        AttributeName=session_id,AttributeType=S \
        AttributeName=sort_key,AttributeType=S \
    --key-schema \
        AttributeName=session_id,KeyType=HASH \
        AttributeName=sort_key,KeyType=RANGE \
    --billing-mode PAY_PER_REQUEST \
    --region "${REGION}" \
    --no-cli-pager

echo "[4/4] ivs-event-buffer TTL 활성화..."
aws dynamodb wait table-exists --table-name ivs-event-buffer --region "${REGION}"
aws dynamodb update-time-to-live \
    --table-name ivs-event-buffer \
    --time-to-live-specification "Enabled=true,AttributeName=ttl" \
    --region "${REGION}" \
    --no-cli-pager

echo ""
echo "DynamoDB 테이블 생성 완료!"
