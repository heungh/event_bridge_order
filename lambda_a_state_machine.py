"""
방안 A: Idempotent 상태 머신 Lambda
- IVS 이벤트 이름에 내재된 논리적 순서(EVENT_ORDER)를 활용
- 도착 순서와 무관하게 올바른 상태를 유지
- 실시간 UI 알림용 (지연 없음)
"""

import json
import boto3

dynamodb = boto3.resource('dynamodb')
state_table = dynamodb.Table('ivs-participant-state')

EVENT_ORDER = {
    "Session Start": 0,
    "Participant Joined": 1,
    "Participant Published": 2,
    "Participant Unpublished": 3,
    "Participant Left": 4,
    "Session End": 5,
}


def lambda_handler(event, context):
    detail = event['detail']
    session_id = detail['session_id']
    participant_id = detail.get('participant_id', 'session')
    event_name = detail['event_name']
    event_time = detail['event_time']
    incoming_order = EVENT_ORDER.get(event_name, -1)

    key = {'session_id': session_id, 'participant_id': participant_id}
    response = state_table.get_item(Key=key)
    current = response.get('Item', {
        'session_id': session_id, 'participant_id': participant_id,
        'state': 'None', 'order': -1, 'cycle': 0, 'last_event_time': None,
    })
    current_order = current.get('order', -1)
    current_cycle = current.get('cycle', 0)

    # 케이스 1: Left 이후 Joined → 새 사이클 (재입장)
    if (current_order >= EVENT_ORDER['Participant Left']
            and event_name == 'Participant Joined'
            and (not current.get('last_event_time')
                 or event_time >= current['last_event_time'])):
        state_table.put_item(Item={
            **key, 'state': event_name, 'order': incoming_order,
            'cycle': current_cycle + 1,
            'last_event_time': event_time, 'updated_at': event_time,
        })
        return {'action': 'NEW_CYCLE', 'state': event_name}

    # 케이스 2: 현재보다 높은 순서 → 상태 업데이트
    elif incoming_order > current_order:
        update_expr = 'SET #s = :state, #o = :order, updated_at = :time'
        expr_values = {':state': event_name, ':order': incoming_order, ':time': event_time}
        if not current.get('last_event_time') or event_time >= current['last_event_time']:
            update_expr += ', last_event_time = :time'
        state_table.update_item(
            Key=key, UpdateExpression=update_expr,
            ExpressionAttributeNames={'#s': 'state', '#o': 'order'},
            ExpressionAttributeValues=expr_values,
        )
        return {'action': 'UPDATED', 'state': event_name}

    # 케이스 3: 현재보다 낮은 순서 → 시간만 보정
    else:
        state_table.update_item(
            Key=key, UpdateExpression='SET #et = :time',
            ExpressionAttributeNames={'#et': f'{event_name.lower().replace(" ", "_")}_time'},
            ExpressionAttributeValues={':time': event_time},
        )
        return {'action': 'BACKFILL', 'state': current.get('state', 'None')}
