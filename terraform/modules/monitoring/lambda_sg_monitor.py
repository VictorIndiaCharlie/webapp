import json
import logging

logger = logging.getLogger()
logger.setLevel(logging.INFO)

def lambda_handler(event, context):
    logger.info("Received Security Group change event: %s", json.dumps(event))
    
    detail = event.get('detail', {})
    event_name = detail.get('eventName')
    user_identity = detail.get('userIdentity', {}).get('arn', 'Unknown')
    source_ip = detail.get('sourceIPAddress', 'Unknown')
    group_id = detail.get('requestParameters', {}).get('groupId', 'Unknown')
    
    logger.warning(
        f"SECURITY ALERT: {event_name} performed by {user_identity} from {source_ip} "
        f"on Security Group {group_id}."
    )
    
    return {"statusCode": 200, "body": "Event processed"}