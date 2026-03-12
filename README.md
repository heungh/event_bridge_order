# IVS EventBridge 이벤트 순서 보장

AWS IVS Real-Time EventBridge 이벤트의 도착 순서가 뒤바뀌는 문제를 해결하기 위한 두 가지 방안입니다.

## 방안 A: Idempotent 상태 머신 (실시간 UI용)

이벤트 이름의 논리적 순서(`Joined(1) → Published(2) → Unpublished(3) → Left(4)`)를 활용하여, 현재 상태보다 높은 순서의 이벤트만 반영합니다.

- 지연 없이 즉시 처리
- DynamoDB 1개 + Lambda 1개

## 방안 B: 버퍼 정렬 + SQS FIFO (데이터 정합성용)

이벤트를 DynamoDB에 2초간 버퍼링한 뒤, `event_time + event_order` 기준으로 정렬하여 SQS FIFO에 전달합니다.

- 재입장(rejoin) 포함 모든 시나리오에서 정확한 순서 보장
- DynamoDB 1개 + Lambda 2개 + SQS FIFO 1개

## 파일 구조

```
├── deploy.sh                       # 통합 배포 스크립트
├── 01_create_dynamodb.sh           # DynamoDB 테이블 생성
├── 02_create_sqs.sh                # SQS FIFO + DLQ 생성
├── 03_create_iam_roles.sh          # IAM 역할 생성
├── 04_deploy_lambda.sh             # Lambda 패키징 및 배포
├── 05_create_eventbridge_rules.sh  # EventBridge 규칙 연결
├── 99_cleanup.sh                   # 전체 리소스 삭제
├── lambda_a_state_machine.py       # 방안 A Lambda
├── lambda_b_receive.py             # 방안 B 이벤트 수신 Lambda
├── lambda_b_flush.py               # 방안 B 정렬/SQS 전송 Lambda
└── integration_test.py             # 통합 테스트 (실제 AWS 리소스 사용)
```

## 사용법

```bash
# 전체 배포
chmod +x *.sh
./deploy.sh

# 방안 A만
./deploy.sh --plan-a

# 방안 B만
./deploy.sh --plan-b

# 리소스 삭제
./deploy.sh --cleanup
```

## 환경 변수

| 변수 | 기본값 | 설명 |
|------|--------|------|
| `AWS_REGION` | `ap-northeast-2` | 배포 리전 |
| `AWS_PROFILE` | (기본 프로필) | AWS CLI 프로필 |

## 테스트

```bash
# 통합 테스트 (실제 AWS 리소스 필요)
python3 integration_test.py
```

| 시나리오 | 방안 A | 방안 B |
|----------|--------|--------|
| 이벤트 순서 셔플 | PASS | PASS |
| 완전 역순 도착 | PASS | PASS |
| 참가자 재입장 | PASS | PASS |
| 동일 초 이벤트 | PASS | PASS |
