"""
IVS EventBridge 이벤트 순서 보장 - 통합 테스트
================================================
실제 AWS 리소스(DynamoDB, Lambda, SQS)를 사용하여 방안 A/B를 검증합니다.

테스트 시나리오:
  1. 기본 셔플: 정상 순서를 섞어서 전달
  2. 완전 역순: Session End → ... → Session Start
  3. 재입장(Rejoin): 1사이클 완료 후 재입장
  4. 동일 초 이벤트: 같은 event_time에 여러 이벤트
"""

import json
import time
import uuid
import boto3
from datetime import datetime, timezone

# ============================================================
REGION = "ap-northeast-2"
# ============================================================

dynamodb = boto3.resource("dynamodb", region_name=REGION)
lambda_client = boto3.client("lambda", region_name=REGION)
sqs_client = boto3.client("sqs", region_name=REGION)
account_id = boto3.client("sts").get_caller_identity()["Account"]

STATE_TABLE = dynamodb.Table("ivs-participant-state")
BUFFER_TABLE = dynamodb.Table("ivs-event-buffer")
FIFO_QUEUE_URL = f"https://sqs.{REGION}.amazonaws.com/{account_id}/ivs-events.fifo"

EVENT_ORDER = {
    "Session Start": 0,
    "Participant Joined": 1,
    "Participant Published": 2,
    "Participant Unpublished": 3,
    "Participant Left": 4,
    "Session End": 5,
}


def make_event(session_id, participant_id, event_name, event_time):
    """EventBridge 형식의 IVS 이벤트 생성"""
    return {
        "version": "0",
        "id": str(uuid.uuid4()),
        "source": "aws.ivs",
        "detail-type": "IVS Stage Update",
        "time": event_time,
        "region": REGION,
        "detail": {
            "session_id": session_id,
            "participant_id": participant_id,
            "event_name": event_name,
            "event_time": event_time,
        },
    }


def invoke_lambda(function_name, payload):
    """Lambda 동기 호출"""
    resp = lambda_client.invoke(
        FunctionName=function_name,
        InvocationType="RequestResponse",
        Payload=json.dumps(payload),
    )
    result = json.loads(resp["Payload"].read())
    if "errorMessage" in (result if isinstance(result, dict) else {}):
        return {"error": result["errorMessage"]}
    return result


def cleanup_ddb(session_id):
    """테스트 전 DynamoDB 데이터 정리"""
    # state 테이블
    resp = STATE_TABLE.query(
        KeyConditionExpression="session_id = :sid",
        ExpressionAttributeValues={":sid": session_id},
    )
    for item in resp.get("Items", []):
        STATE_TABLE.delete_item(
            Key={"session_id": item["session_id"], "participant_id": item["participant_id"]}
        )
    # buffer 테이블
    resp = BUFFER_TABLE.query(
        KeyConditionExpression="session_id = :sid",
        ExpressionAttributeValues={":sid": session_id},
    )
    for item in resp.get("Items", []):
        BUFFER_TABLE.delete_item(
            Key={"session_id": item["session_id"], "sort_key": item["sort_key"]}
        )


def purge_sqs():
    """SQS 큐 비우기"""
    try:
        sqs_client.purge_queue(QueueUrl=FIFO_QUEUE_URL)
        time.sleep(1)
    except sqs_client.exceptions.PurgeQueueInProgress:
        time.sleep(61)  # purge는 60초에 1번만 가능


def receive_all_sqs():
    """SQS에서 모든 메시지 수신"""
    messages = []
    for _ in range(10):
        resp = sqs_client.receive_message(
            QueueUrl=FIFO_QUEUE_URL,
            MaxNumberOfMessages=10,
            WaitTimeSeconds=2,
        )
        batch = resp.get("Messages", [])
        if not batch:
            break
        for msg in batch:
            body = json.loads(msg["Body"])
            messages.append(body)
            sqs_client.delete_message(
                QueueUrl=FIFO_QUEUE_URL,
                ReceiptHandle=msg["ReceiptHandle"],
            )
    return messages


# ============================================================
#  방안 A 테스트: Idempotent 상태 머신
# ============================================================
def test_plan_a(test_name, events_in_arrival_order, expected_final_state):
    """방안 A 테스트: Lambda 직접 호출 → DynamoDB 상태 확인"""
    session_id = events_in_arrival_order[0]["detail"]["session_id"]
    participant_id = events_in_arrival_order[0]["detail"].get("participant_id", "session")
    cleanup_ddb(session_id)

    print(f"\n  [방안 A] {test_name}")
    arrival = [e["detail"]["event_name"] for e in events_in_arrival_order]
    print(f"    도착 순서: {' → '.join(arrival)}")

    results = []
    for ev in events_in_arrival_order:
        result = invoke_lambda("ivs-state-machine", ev)
        action = result.get("action", result.get("error", "???"))
        state = result.get("state", "???")
        results.append(f"{ev['detail']['event_name']}→{action}({state})")

    print(f"    처리 결과: {' | '.join(results)}")

    # DynamoDB에서 최종 상태 확인
    resp = STATE_TABLE.get_item(
        Key={"session_id": session_id, "participant_id": participant_id}
    )
    item = resp.get("Item", {})
    actual_state = item.get("state", "None")
    actual_order = int(item.get("order", -1))

    passed = actual_state == expected_final_state
    icon = "PASS" if passed else "FAIL"
    print(f"    DynamoDB 최종 상태: {actual_state} (order={actual_order})")
    print(f"    기대값: {expected_final_state} → [{icon}]")
    return passed


# ============================================================
#  방안 B 테스트: 버퍼 → 정렬 → SQS FIFO
# ============================================================
def test_plan_b(test_name, events_in_arrival_order, expected_order):
    """방안 B 테스트: receive Lambda → DynamoDB 버퍼 → flush Lambda → SQS 순서 확인"""
    session_id = events_in_arrival_order[0]["detail"]["session_id"]
    cleanup_ddb(session_id)

    print(f"\n  [방안 B] {test_name}")
    arrival = [e["detail"]["event_name"] for e in events_in_arrival_order]
    print(f"    도착 순서: {' → '.join(arrival)}")

    # Step 1: receive Lambda 호출 (DynamoDB 버퍼에 저장)
    for ev in events_in_arrival_order:
        result = invoke_lambda("ivs-event-receive", ev)
        if "error" in (result if isinstance(result, dict) else {}):
            print(f"    ERROR in receive: {result}")
            return False

    # Step 2: DynamoDB 버퍼 내용 확인 (ScanIndexForward=True → 자동 정렬)
    resp = BUFFER_TABLE.query(
        KeyConditionExpression="session_id = :sid",
        ExpressionAttributeValues={":sid": session_id},
        ScanIndexForward=True,
    )
    buffer_items = resp.get("Items", [])
    buffer_order = [item["event_name"] for item in buffer_items]
    print(f"    DynamoDB 버퍼(정렬): {' → '.join(buffer_order)}")

    buffer_correct = buffer_order == expected_order
    print(f"    기대 순서:           {' → '.join(expected_order)}")
    print(f"    DynamoDB 정렬: [{'PASS' if buffer_correct else 'FAIL'}]")

    # Step 3: flush Lambda 호출 (DynamoDB → SQS FIFO)
    flush_result = invoke_lambda("ivs-event-flush", {"session_id": session_id})
    processed = flush_result.get("processed", 0) if isinstance(flush_result, dict) else 0
    print(f"    Flush 처리: {processed}건 → SQS FIFO")

    # Step 4: SQS에서 수신하여 순서 확인
    time.sleep(1)
    messages = receive_all_sqs()
    sqs_order = [json.loads(m["event_data"])["detail"]["event_name"] if "event_data" in m
                 else m.get("detail", {}).get("event_name", "?")
                 for m in messages]

    # SQS 메시지에서 event_name 추출 (flush에서 event_data로 전송)
    if not sqs_order or sqs_order[0] == "?":
        # messages 자체가 EventBridge 원본 형태일 수 있음
        sqs_order = []
        for m in messages:
            if "detail" in m:
                sqs_order.append(m["detail"]["event_name"])
            else:
                body = m
                if isinstance(body, str):
                    body = json.loads(body)
                sqs_order.append(body.get("detail", {}).get("event_name", "?"))

    sqs_correct = sqs_order == expected_order
    print(f"    SQS FIFO 수신 순서: {' → '.join(sqs_order) if sqs_order else '(비어있음)'}")
    print(f"    SQS 순서: [{'PASS' if sqs_correct else 'FAIL'}]")

    return buffer_correct and sqs_correct


# ============================================================
#  테스트 시나리오 정의
# ============================================================
def run_all_tests():
    print("=" * 65)
    print("  IVS EventBridge 통합 테스트 (실제 AWS 리소스)")
    print(f"  리전: {REGION} | 계정: {account_id}")
    print(f"  시간: {datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}")
    print("=" * 65)

    # SQS 비우기
    print("\n  SQS 큐 초기화 중...")
    purge_sqs()

    results = []
    ts = "2026-03-12T10:30:"
    sid_prefix = f"test-{uuid.uuid4().hex[:8]}"

    # ----------------------------------------------------------
    # 시나리오 1: 기본 셔플
    # ----------------------------------------------------------
    print("\n" + "-" * 65)
    print("  시나리오 1: 기본 셔플 (Published → Left → Joined → Unpublished)")
    print("-" * 65)

    s1_id = f"{sid_prefix}-scenario1"
    p1_id = "participant-001"
    s1_events_correct = [
        make_event(s1_id, p1_id, "Participant Joined", f"{ts}10Z"),
        make_event(s1_id, p1_id, "Participant Published", f"{ts}11Z"),
        make_event(s1_id, p1_id, "Participant Unpublished", f"{ts}12Z"),
        make_event(s1_id, p1_id, "Participant Left", f"{ts}13Z"),
    ]
    # 셔플 순서: Published → Left → Joined → Unpublished
    s1_shuffled = [s1_events_correct[1], s1_events_correct[3],
                   s1_events_correct[0], s1_events_correct[2]]
    s1_expected_order = ["Participant Joined", "Participant Published",
                         "Participant Unpublished", "Participant Left"]

    r = test_plan_a("기본 셔플", s1_shuffled, "Participant Left")
    results.append(("A-1 기본 셔플", r))

    r = test_plan_b("기본 셔플", s1_shuffled, s1_expected_order)
    results.append(("B-1 기본 셔플", r))

    # ----------------------------------------------------------
    # 시나리오 2: 완전 역순
    # ----------------------------------------------------------
    print("\n" + "-" * 65)
    print("  시나리오 2: 완전 역순 (Left → Unpublished → Published → Joined)")
    print("-" * 65)

    s2_id = f"{sid_prefix}-scenario2"
    p2_id = "participant-002"
    s2_events = [
        make_event(s2_id, p2_id, "Participant Joined", f"{ts}20Z"),
        make_event(s2_id, p2_id, "Participant Published", f"{ts}21Z"),
        make_event(s2_id, p2_id, "Participant Unpublished", f"{ts}22Z"),
        make_event(s2_id, p2_id, "Participant Left", f"{ts}23Z"),
    ]
    s2_reversed = list(reversed(s2_events))
    s2_expected_order = ["Participant Joined", "Participant Published",
                         "Participant Unpublished", "Participant Left"]

    r = test_plan_a("완전 역순", s2_reversed, "Participant Left")
    results.append(("A-2 완전 역순", r))

    r = test_plan_b("완전 역순", s2_reversed, s2_expected_order)
    results.append(("B-2 완전 역순", r))

    # ----------------------------------------------------------
    # 시나리오 3: 재입장 (Rejoin)
    # ----------------------------------------------------------
    print("\n" + "-" * 65)
    print("  시나리오 3: 재입장 (1사이클 완료 → 재입장)")
    print("-" * 65)

    s3_id = f"{sid_prefix}-scenario3"
    p3_id = "participant-003"
    # 1사이클: Joined(30) → Published(31) → Unpublished(32) → Left(33)
    # 2사이클: Joined(40) → Published(41) → Unpublished(42) → Left(43)
    s3_cycle1 = [
        make_event(s3_id, p3_id, "Participant Joined", f"{ts}30Z"),
        make_event(s3_id, p3_id, "Participant Published", f"{ts}31Z"),
        make_event(s3_id, p3_id, "Participant Unpublished", f"{ts}32Z"),
        make_event(s3_id, p3_id, "Participant Left", f"{ts}33Z"),
    ]
    s3_cycle2 = [
        make_event(s3_id, p3_id, "Participant Joined", f"{ts}40Z"),
        make_event(s3_id, p3_id, "Participant Published", f"{ts}41Z"),
        make_event(s3_id, p3_id, "Participant Unpublished", f"{ts}42Z"),
        make_event(s3_id, p3_id, "Participant Left", f"{ts}43Z"),
    ]
    # 현실적 셔플: 1사이클 정상 도착 → 2사이클 셔플 도착
    s3_arrival = s3_cycle1 + [s3_cycle2[1], s3_cycle2[0], s3_cycle2[3], s3_cycle2[2]]

    s3_expected_order_b = [
        "Participant Joined", "Participant Published",
        "Participant Unpublished", "Participant Left",
        "Participant Joined", "Participant Published",
        "Participant Unpublished", "Participant Left",
    ]

    r = test_plan_a("재입장 (현실적 셔플)", s3_arrival, "Participant Left")
    results.append(("A-3 재입장", r))

    r = test_plan_b("재입장 (현실적 셔플)", s3_arrival, s3_expected_order_b)
    results.append(("B-3 재입장", r))

    # ----------------------------------------------------------
    # 시나리오 4: 동일 초 이벤트 (event_order로 구분)
    # ----------------------------------------------------------
    print("\n" + "-" * 65)
    print("  시나리오 4: 동일 초 이벤트 (같은 초에 Joined + Published)")
    print("-" * 65)

    s4_id = f"{sid_prefix}-scenario4"
    p4_id = "participant-004"
    same_time = f"{ts}50Z"
    s4_events = [
        make_event(s4_id, p4_id, "Participant Joined", same_time),
        make_event(s4_id, p4_id, "Participant Published", same_time),
        make_event(s4_id, p4_id, "Participant Unpublished", f"{ts}51Z"),
        make_event(s4_id, p4_id, "Participant Left", f"{ts}52Z"),
    ]
    # 역순 도착
    s4_reversed = [s4_events[1], s4_events[0], s4_events[3], s4_events[2]]
    s4_expected_order = ["Participant Joined", "Participant Published",
                         "Participant Unpublished", "Participant Left"]

    r = test_plan_a("동일 초 이벤트", s4_reversed, "Participant Left")
    results.append(("A-4 동일 초", r))

    r = test_plan_b("동일 초 이벤트", s4_reversed, s4_expected_order)
    results.append(("B-4 동일 초", r))

    # ----------------------------------------------------------
    # 결과 요약
    # ----------------------------------------------------------
    print("\n" + "=" * 65)
    print("  테스트 결과 요약")
    print("=" * 65)
    all_passed = True
    for name, passed in results:
        icon = "PASS" if passed else "FAIL"
        print(f"    [{icon}] {name}")
        if not passed:
            all_passed = False

    print()
    if all_passed:
        print("  >>> 전체 테스트 통과! <<<")
    else:
        failed = [n for n, p in results if not p]
        print(f"  >>> {len(failed)}건 실패: {', '.join(failed)} <<<")
    print("=" * 65)


if __name__ == "__main__":
    run_all_tests()
