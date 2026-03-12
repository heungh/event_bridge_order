"""
방안 B - Lambda A: 이벤트 수신 및 DynamoDB 버퍼 저장
- EventBridge 이벤트를 수신하여 DynamoDB에 임시 저장
- sort_key = event_time#event_order 로 자동 정렬 가능하게 설계
- 2초 후 정렬 Lambda를 트리거하는 EventBridge Scheduler 생성
"""

import json
import boto3
from datetime import datetime, timedelta

dynamodb = boto3.resource('dynamodb')
buffer_table = dynamodb.Table('ivs-event-buffer')
scheduler = boto3.client('scheduler')

EVENT_ORDER = {
    "Session Start": 0, "Participant Joined": 1,
    "Participant Published": 2, "Participant Unpublished": 3,
    "Participant Left": 4, "Session End": 5,
}

# ============================================================
# 아래 값을 실제 환경에 맞게 수정하세요
FLUSH_LAMBDA_ARN = 'arn:aws:lambda:ap-northeast-2:ACCOUNT_ID:function:ivs-event-flush'
SCHEDULER_ROLE_ARN = 'arn:aws:iam::ACCOUNT_ID:role/ivs-scheduler-role'
# ============================================================


def lambda_handler(event, context):
    detail = event['detail']
    session_id = detail['session_id']
    event_name = detail['event_name']
    event_time = detail['event_time']
    event_order = EVENT_ORDER.get(event_name, 99)
    sort_key = f"{event_time}#{event_order:02d}"

    buffer_table.put_item(Item={
        'session_id': session_id, 'sort_key': sort_key,
        'event_data': json.dumps(event),
        'event_name': event_name, 'event_time': event_time,
        'event_order': event_order, 'processed': False,
        'received_at': datetime.utcnow().isoformat() + 'Z',
    })

    # 2초 후 정렬 Lambda 트리거
    schedule_name = f"flush-{session_id.replace(':', '-')}"
    flush_time = datetime.utcnow() + timedelta(seconds=2)
    try:
        scheduler.create_schedule(
            Name=schedule_name,
            ScheduleExpression=f"at({flush_time.strftime('%Y-%m-%dT%H:%M:%S')})",
            FlexibleTimeWindow={'Mode': 'OFF'},
            Target={
                'Arn': FLUSH_LAMBDA_ARN,
                'RoleArn': SCHEDULER_ROLE_ARN,
                'Input': json.dumps({'session_id': session_id}),
            },
            ActionAfterCompletion='DELETE',
        )
    except scheduler.exceptions.ConflictException:
        pass  # 이미 스케줄 존재 → 무시

    return {'statusCode': 200}
