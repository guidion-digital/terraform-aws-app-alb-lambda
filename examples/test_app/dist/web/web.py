import json


def handler(event, context):
    """Minimal ALB target: echoes what the ALB passed in (method and path only)."""
    return {
        "statusCode": 200,
        "statusDescription": "200 OK",
        "isBase64Encoded": False,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps({
            "method": event.get("httpMethod"),
            "path": event.get("path"),
            "function_version": context.function_version,
        }),
    }
