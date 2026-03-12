#!/bin/bash
# ============================================================
# EventBridge 규칙 생성 스크립트
# - IVS Real-Time 이벤트를 Lambda에 연결
# ============================================================
set -euo pipefail

REGION="${AWS_REGION:-ap-northeast-2}"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo "========================================="
echo " EventBridge 규칙 생성 (리전: ${REGION})"
echo "========================================="

# IVS 이벤트 패턴
EVENT_PATTERN='{
    "source": ["aws.ivs"],
    "detail-type": [
        "IVS Stage Update"
    ]
}'

# 방안 A: 상태 머신 Lambda 연결
echo ""
echo "[1/4] 방안 A 규칙 생성: ivs-state-machine-rule..."
aws events put-rule \
    --name ivs-state-machine-rule \
    --event-pattern "${EVENT_PATTERN}" \
    --state ENABLED \
    --region "${REGION}" \
    --no-cli-pager

echo "[2/4] 방안 A 타겟 설정..."
aws events put-targets \
    --rule ivs-state-machine-rule \
    --targets "Id=state-machine-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:ivs-state-machine" \
    --region "${REGION}" \
    --no-cli-pager

# Lambda 리소스 기반 정책 추가 (EventBridge → Lambda 호출 허용)
aws lambda add-permission \
    --function-name ivs-state-machine \
    --statement-id eventbridge-invoke \
    --action lambda:InvokeFunction \
    --principal events.amazonaws.com \
    --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/ivs-state-machine-rule" \
    --region "${REGION}" \
    --no-cli-pager

# 방안 B: 이벤트 수신 Lambda 연결
echo ""
echo "[3/4] 방안 B 규칙 생성: ivs-event-receive-rule..."
aws events put-rule \
    --name ivs-event-receive-rule \
    --event-pattern "${EVENT_PATTERN}" \
    --state ENABLED \
    --region "${REGION}" \
    --no-cli-pager

echo "[4/4] 방안 B 타겟 설정..."
aws events put-targets \
    --rule ivs-event-receive-rule \
    --targets "Id=event-receive-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:ivs-event-receive" \
    --region "${REGION}" \
    --no-cli-pager

aws lambda add-permission \
    --function-name ivs-event-receive \
    --statement-id eventbridge-invoke \
    --action lambda:InvokeFunction \
    --principal events.amazonaws.com \
    --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/ivs-event-receive-rule" \
    --region "${REGION}" \
    --no-cli-pager

echo ""
echo "EventBridge 규칙 생성 완료!"
echo ""
echo "생성된 규칙:"
echo "  - ivs-state-machine-rule  → ivs-state-machine (방안 A)"
echo "  - ivs-event-receive-rule  → ivs-event-receive (방안 B)"
