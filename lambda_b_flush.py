"""
방안 B - Lambda B: 버퍼 정렬 및 SQS FIFO 전송
- DynamoDB에서 미처리 이벤트를 event_time#event_order 순으로 조회
- 정렬된 순서대로 SQS FIFO Queue에 전송
- MessageGroupId = session_id 로 세션별 순서 보장
"""

import json
import boto3

dynamodb = boto3.resource('dynamodb')
buffer_table = dynamodb.Table('ivs-event-buffer')
sqs = boto3.client('sqs')

# ============================================================
# 아래 값을 실제 환경에 맞게 수정하세요
FIFO_QUEUE_URL = 'https://sqs.ap-northeast-2.amazonaws.com/ACCOUNT_ID/ivs-events.fifo'
# ============================================================


def lambda_handler(event, context):
    session_id = event['session_id']

    response = buffer_table.query(
        KeyConditionExpression='session_id = :sid',
        FilterExpression='#p = :false',
        ExpressionAttributeNames={'#p': 'processed'},
        ExpressionAttributeValues={':sid': session_id, ':false': False},
        ScanIndexForward=True,  # sort_key 오름차순 = 시간순 정렬
    )

    for item in response.get('Items', []):
        event_data = json.loads(item['event_data'])
        sqs.send_message(
            QueueUrl=FIFO_QUEUE_URL,
            MessageBody=item['event_data'],
            MessageGroupId=session_id,
            MessageDeduplicationId=event_data.get('id', item['sort_key']),
        )
        buffer_table.update_item(
            Key={'session_id': session_id, 'sort_key': item['sort_key']},
            UpdateExpression='SET #p = :true',
            ExpressionAttributeNames={'#p': 'processed'},
            ExpressionAttributeValues={':true': True},
        )

    return {'statusCode': 200, 'processed': len(response.get('Items', []))}
