#!/bin/bash
# ============================================================
# Lambda 함수 배포 스크립트
# - ivs-state-machine: 방안 A (상태 머신)
# - ivs-event-receive: 방안 B (이벤트 수신/버퍼 저장)
# - ivs-event-flush: 방안 B (정렬/SQS 전송)
# ============================================================
set -euo pipefail

REGION="${AWS_REGION:-ap-northeast-2}"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LAMBDA_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/ivs-event-lambda-role"
RUNTIME="python3.12"

echo "========================================="
echo " Lambda 함수 배포 (리전: ${REGION})"
echo "========================================="

# IAM 역할 전파 대기
echo ""
echo "IAM 역할 전파 대기 (10초)..."
sleep 10

# 임시 디렉토리
TMPDIR=$(mktemp -d)
trap "rm -rf ${TMPDIR}" EXIT

# ---- Lambda A: 상태 머신 ----
echo ""
echo "[1/3] ivs-state-machine 배포..."
cp "${SCRIPT_DIR}/lambda_a_state_machine.py" "${TMPDIR}/lambda_function.py"
(cd "${TMPDIR}" && zip -q lambda_a.zip lambda_function.py)

aws lambda create-function \
    --function-name ivs-state-machine \
    --runtime "${RUNTIME}" \
    --handler lambda_function.lambda_handler \
    --role "${LAMBDA_ROLE_ARN}" \
    --zip-file "fileb://${TMPDIR}/lambda_a.zip" \
    --timeout 30 \
    --memory-size 128 \
    --region "${REGION}" \
    --no-cli-pager

# ---- Lambda B-Receive: 이벤트 수신 ----
echo ""
echo "[2/3] ivs-event-receive 배포..."
# lambda_b_receive.py 내의 ACCOUNT_ID를 실제 값으로 치환
sed "s/ACCOUNT_ID/${ACCOUNT_ID}/g" "${SCRIPT_DIR}/lambda_b_receive.py" > "${TMPDIR}/lambda_function.py"
(cd "${TMPDIR}" && zip -q lambda_b_receive.zip lambda_function.py)

aws lambda create-function \
    --function-name ivs-event-receive \
    --runtime "${RUNTIME}" \
    --handler lambda_function.lambda_handler \
    --role "${LAMBDA_ROLE_ARN}" \
    --zip-file "fileb://${TMPDIR}/lambda_b_receive.zip" \
    --timeout 30 \
    --memory-size 128 \
    --region "${REGION}" \
    --no-cli-pager

# ---- Lambda B-Flush: 정렬 및 SQS 전송 ----
echo ""
echo "[3/3] ivs-event-flush 배포..."
# lambda_b_flush.py 내의 ACCOUNT_ID를 실제 값으로 치환
sed "s/ACCOUNT_ID/${ACCOUNT_ID}/g" "${SCRIPT_DIR}/lambda_b_flush.py" > "${TMPDIR}/lambda_function.py"
(cd "${TMPDIR}" && zip -q lambda_b_flush.zip lambda_function.py)

aws lambda create-function \
    --function-name ivs-event-flush \
    --runtime "${RUNTIME}" \
    --handler lambda_function.lambda_handler \
    --role "${LAMBDA_ROLE_ARN}" \
    --zip-file "fileb://${TMPDIR}/lambda_b_flush.zip" \
    --timeout 60 \
    --memory-size 128 \
    --region "${REGION}" \
    --no-cli-pager

echo ""
echo "Lambda 함수 배포 완료!"
echo ""
echo "배포된 함수:"
echo "  - ivs-state-machine   (방안 A: 상태 머신)"
echo "  - ivs-event-receive   (방안 B: 이벤트 수신)"
echo "  - ivs-event-flush     (방안 B: 버퍼 정렬/SQS 전송)"
