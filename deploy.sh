#!/bin/bash
# ============================================================
#  IVS EventBridge 이벤트 순서 보장 - 통합 배포 스크립트
# ============================================================
#
#  사용법:
#    ./deploy.sh              # 전체 배포 (방안 A + B 모두)
#    ./deploy.sh --plan-a     # 방안 A만 배포 (상태 머신)
#    ./deploy.sh --plan-b     # 방안 B만 배포 (버퍼 정렬 + SQS FIFO)
#    ./deploy.sh --cleanup    # 전체 리소스 삭제
#
#  환경변수:
#    AWS_REGION   리전 (기본: ap-northeast-2)
#    AWS_PROFILE  AWS CLI 프로필 (선택)
#
# ============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REGION="${AWS_REGION:-ap-northeast-2}"
DEPLOY_MODE="${1:-all}"

# 색상 (터미널 지원 시)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_header() {
    echo ""
    echo -e "${BLUE}============================================${NC}"
    echo -e "${BLUE}  $1${NC}"
    echo -e "${BLUE}============================================${NC}"
}

print_step() {
    echo -e "${GREEN}▶ $1${NC}"
}

print_warn() {
    echo -e "${YELLOW}⚠ $1${NC}"
}

print_error() {
    echo -e "${RED}✗ $1${NC}"
}

# 사전 체크
check_prerequisites() {
    print_header "사전 환경 체크"

    # AWS CLI 설치 확인
    if ! command -v aws &> /dev/null; then
        print_error "AWS CLI가 설치되어 있지 않습니다."
        echo "  설치: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
        exit 1
    fi
    print_step "AWS CLI: $(aws --version 2>&1 | head -1)"

    # zip 설치 확인
    if ! command -v zip &> /dev/null; then
        print_error "zip이 설치되어 있지 않습니다."
        echo "  macOS: brew install zip"
        echo "  Linux: sudo yum install zip 또는 sudo apt install zip"
        exit 1
    fi
    print_step "zip: 설치됨"

    # AWS 자격 증명 확인
    if ! aws sts get-caller-identity --region "${REGION}" &> /dev/null; then
        print_error "AWS 자격 증명을 확인할 수 없습니다."
        echo "  aws configure 또는 AWS_PROFILE 환경변수를 설정하세요."
        exit 1
    fi

    ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
    CALLER_ARN=$(aws sts get-caller-identity --query Arn --output text)
    print_step "AWS 계정: ${ACCOUNT_ID}"
    print_step "호출자:   ${CALLER_ARN}"
    print_step "리전:     ${REGION}"
}

# 실행 권한 부여
make_executable() {
    chmod +x "${SCRIPT_DIR}"/*.sh
}

# 배포 요약
print_summary() {
    local mode=$1
    print_header "배포 요약"

    echo ""
    echo "  리전:     ${REGION}"
    echo "  계정:     ${ACCOUNT_ID}"
    echo ""

    case "${mode}" in
        all)
            echo "  배포 대상: 방안 A (상태 머신) + 방안 B (버퍼 정렬)"
            echo ""
            echo "  생성될 리소스:"
            echo "    DynamoDB:    ivs-participant-state, ivs-event-buffer"
            echo "    SQS FIFO:    ivs-events.fifo, ivs-events-dlq.fifo"
            echo "    Lambda:      ivs-state-machine, ivs-event-receive, ivs-event-flush"
            echo "    IAM:         ivs-event-lambda-role, ivs-scheduler-role"
            echo "    EventBridge: ivs-state-machine-rule, ivs-event-receive-rule"
            ;;
        --plan-a)
            echo "  배포 대상: 방안 A (상태 머신)만"
            echo ""
            echo "  생성될 리소스:"
            echo "    DynamoDB:    ivs-participant-state"
            echo "    Lambda:      ivs-state-machine"
            echo "    IAM:         ivs-event-lambda-role"
            echo "    EventBridge: ivs-state-machine-rule"
            ;;
        --plan-b)
            echo "  배포 대상: 방안 B (버퍼 정렬)만"
            echo ""
            echo "  생성될 리소스:"
            echo "    DynamoDB:    ivs-event-buffer"
            echo "    SQS FIFO:    ivs-events.fifo, ivs-events-dlq.fifo"
            echo "    Lambda:      ivs-event-receive, ivs-event-flush"
            echo "    IAM:         ivs-event-lambda-role, ivs-scheduler-role"
            echo "    EventBridge: ivs-event-receive-rule"
            ;;
    esac

    echo ""
    read -p "계속 진행하시겠습니까? (yes/no): " CONFIRM
    if [ "${CONFIRM}" != "yes" ]; then
        echo "취소되었습니다."
        exit 0
    fi
}

# ---- 메인 실행 ----

case "${DEPLOY_MODE}" in
    --cleanup)
        check_prerequisites
        bash "${SCRIPT_DIR}/99_cleanup.sh"
        exit 0
        ;;
    --help|-h)
        echo "사용법: ./deploy.sh [옵션]"
        echo ""
        echo "옵션:"
        echo "  (없음)       전체 배포 (방안 A + B)"
        echo "  --plan-a     방안 A만 배포 (Idempotent 상태 머신)"
        echo "  --plan-b     방안 B만 배포 (버퍼 정렬 + SQS FIFO)"
        echo "  --cleanup    전체 리소스 삭제"
        echo "  --help       도움말"
        echo ""
        echo "환경변수:"
        echo "  AWS_REGION   리전 (기본: ap-northeast-2)"
        echo "  AWS_PROFILE  AWS CLI 프로필"
        exit 0
        ;;
    all|--plan-a|--plan-b)
        ;;
    *)
        print_error "알 수 없는 옵션: ${DEPLOY_MODE}"
        echo "사용법: ./deploy.sh [--plan-a|--plan-b|--cleanup|--help]"
        exit 1
        ;;
esac

make_executable
check_prerequisites
print_summary "${DEPLOY_MODE}"

FAILED=0

# Step 1: DynamoDB
print_header "Step 1/5: DynamoDB 테이블 생성"
case "${DEPLOY_MODE}" in
    all)
        bash "${SCRIPT_DIR}/01_create_dynamodb.sh" || FAILED=1
        ;;
    --plan-a)
        print_step "ivs-participant-state 테이블만 생성..."
        aws dynamodb create-table \
            --table-name ivs-participant-state \
            --attribute-definitions \
                AttributeName=session_id,AttributeType=S \
                AttributeName=participant_id,AttributeType=S \
            --key-schema \
                AttributeName=session_id,KeyType=HASH \
                AttributeName=participant_id,KeyType=RANGE \
            --billing-mode PAY_PER_REQUEST \
            --region "${REGION}" --no-cli-pager || FAILED=1
        aws dynamodb wait table-exists --table-name ivs-participant-state --region "${REGION}"
        aws dynamodb update-time-to-live \
            --table-name ivs-participant-state \
            --time-to-live-specification "Enabled=true,AttributeName=ttl" \
            --region "${REGION}" --no-cli-pager || FAILED=1
        ;;
    --plan-b)
        print_step "ivs-event-buffer 테이블만 생성..."
        aws dynamodb create-table \
            --table-name ivs-event-buffer \
            --attribute-definitions \
                AttributeName=session_id,AttributeType=S \
                AttributeName=sort_key,AttributeType=S \
            --key-schema \
                AttributeName=session_id,KeyType=HASH \
                AttributeName=sort_key,KeyType=RANGE \
            --billing-mode PAY_PER_REQUEST \
            --region "${REGION}" --no-cli-pager || FAILED=1
        aws dynamodb wait table-exists --table-name ivs-event-buffer --region "${REGION}"
        aws dynamodb update-time-to-live \
            --table-name ivs-event-buffer \
            --time-to-live-specification "Enabled=true,AttributeName=ttl" \
            --region "${REGION}" --no-cli-pager || FAILED=1
        ;;
esac
if [ $FAILED -ne 0 ]; then print_error "DynamoDB 생성 실패"; exit 1; fi

# Step 2: SQS (방안 B만)
print_header "Step 2/5: SQS FIFO 큐 생성"
case "${DEPLOY_MODE}" in
    all|--plan-b)
        bash "${SCRIPT_DIR}/02_create_sqs.sh" || FAILED=1
        ;;
    --plan-a)
        print_warn "방안 A에서는 SQS가 필요하지 않습니다. 건너뜁니다."
        ;;
esac
if [ $FAILED -ne 0 ]; then print_error "SQS 생성 실패"; exit 1; fi

# Step 3: IAM
print_header "Step 3/5: IAM 역할 생성"
bash "${SCRIPT_DIR}/03_create_iam_roles.sh" || FAILED=1
if [ $FAILED -ne 0 ]; then print_error "IAM 생성 실패"; exit 1; fi

# Step 4: Lambda
print_header "Step 4/5: Lambda 함수 배포"
case "${DEPLOY_MODE}" in
    all)
        bash "${SCRIPT_DIR}/04_deploy_lambda.sh" || FAILED=1
        ;;
    --plan-a)
        print_step "ivs-state-machine Lambda만 배포..."
        echo "IAM 역할 전파 대기 (10초)..."
        sleep 10
        TMPDIR=$(mktemp -d)
        trap "rm -rf ${TMPDIR}" EXIT
        cp "${SCRIPT_DIR}/lambda_a_state_machine.py" "${TMPDIR}/lambda_function.py"
        (cd "${TMPDIR}" && zip -q lambda_a.zip lambda_function.py)
        aws lambda create-function \
            --function-name ivs-state-machine \
            --runtime python3.12 \
            --handler lambda_function.lambda_handler \
            --role "arn:aws:iam::${ACCOUNT_ID}:role/ivs-event-lambda-role" \
            --zip-file "fileb://${TMPDIR}/lambda_a.zip" \
            --timeout 30 --memory-size 128 \
            --region "${REGION}" --no-cli-pager || FAILED=1
        ;;
    --plan-b)
        print_step "ivs-event-receive, ivs-event-flush Lambda만 배포..."
        echo "IAM 역할 전파 대기 (10초)..."
        sleep 10
        TMPDIR=$(mktemp -d)
        trap "rm -rf ${TMPDIR}" EXIT
        sed "s/ACCOUNT_ID/${ACCOUNT_ID}/g" "${SCRIPT_DIR}/lambda_b_receive.py" > "${TMPDIR}/lambda_function.py"
        (cd "${TMPDIR}" && zip -q lambda_b_receive.zip lambda_function.py)
        aws lambda create-function \
            --function-name ivs-event-receive \
            --runtime python3.12 \
            --handler lambda_function.lambda_handler \
            --role "arn:aws:iam::${ACCOUNT_ID}:role/ivs-event-lambda-role" \
            --zip-file "fileb://${TMPDIR}/lambda_b_receive.zip" \
            --timeout 30 --memory-size 128 \
            --region "${REGION}" --no-cli-pager || FAILED=1
        sed "s/ACCOUNT_ID/${ACCOUNT_ID}/g" "${SCRIPT_DIR}/lambda_b_flush.py" > "${TMPDIR}/lambda_function.py"
        (cd "${TMPDIR}" && zip -q lambda_b_flush.zip lambda_function.py)
        aws lambda create-function \
            --function-name ivs-event-flush \
            --runtime python3.12 \
            --handler lambda_function.lambda_handler \
            --role "arn:aws:iam::${ACCOUNT_ID}:role/ivs-event-lambda-role" \
            --zip-file "fileb://${TMPDIR}/lambda_b_flush.zip" \
            --timeout 60 --memory-size 128 \
            --region "${REGION}" --no-cli-pager || FAILED=1
        ;;
esac
if [ $FAILED -ne 0 ]; then print_error "Lambda 배포 실패"; exit 1; fi

# Step 5: EventBridge 규칙
print_header "Step 5/5: EventBridge 규칙 생성"
case "${DEPLOY_MODE}" in
    all)
        bash "${SCRIPT_DIR}/05_create_eventbridge_rules.sh" || FAILED=1
        ;;
    --plan-a)
        print_step "방안 A EventBridge 규칙만 생성..."
        EVENT_PATTERN='{"source":["aws.ivs"],"detail-type":["IVS Stage Update"]}'
        aws events put-rule --name ivs-state-machine-rule \
            --event-pattern "${EVENT_PATTERN}" --state ENABLED \
            --region "${REGION}" --no-cli-pager || FAILED=1
        aws events put-targets --rule ivs-state-machine-rule \
            --targets "Id=state-machine-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:ivs-state-machine" \
            --region "${REGION}" --no-cli-pager || FAILED=1
        aws lambda add-permission --function-name ivs-state-machine \
            --statement-id eventbridge-invoke --action lambda:InvokeFunction \
            --principal events.amazonaws.com \
            --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/ivs-state-machine-rule" \
            --region "${REGION}" --no-cli-pager || FAILED=1
        ;;
    --plan-b)
        print_step "방안 B EventBridge 규칙만 생성..."
        EVENT_PATTERN='{"source":["aws.ivs"],"detail-type":["IVS Stage Update"]}'
        aws events put-rule --name ivs-event-receive-rule \
            --event-pattern "${EVENT_PATTERN}" --state ENABLED \
            --region "${REGION}" --no-cli-pager || FAILED=1
        aws events put-targets --rule ivs-event-receive-rule \
            --targets "Id=event-receive-target,Arn=arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:ivs-event-receive" \
            --region "${REGION}" --no-cli-pager || FAILED=1
        aws lambda add-permission --function-name ivs-event-receive \
            --statement-id eventbridge-invoke --action lambda:InvokeFunction \
            --principal events.amazonaws.com \
            --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/ivs-event-receive-rule" \
            --region "${REGION}" --no-cli-pager || FAILED=1
        ;;
esac
if [ $FAILED -ne 0 ]; then print_error "EventBridge 규칙 생성 실패"; exit 1; fi

# 완료
print_header "배포 완료!"
echo ""
echo "  리전:   ${REGION}"
echo "  계정:   ${ACCOUNT_ID}"
echo "  모드:   ${DEPLOY_MODE}"
echo ""
echo "  삭제하려면: ./deploy.sh --cleanup"
echo ""
