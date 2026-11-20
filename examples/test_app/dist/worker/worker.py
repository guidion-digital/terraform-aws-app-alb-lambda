import json


def handler(event, context):
    """Logs where the invocation came from: SQS records or an EventBridge rule's input."""
    if "Records" in event:
        print(json.dumps({"source": "sqs", "count": len(event["Records"]), "version": context.function_version}))
        return {"batchItemFailures": []}

    print(json.dumps({"source": "eventbridge", "input": event, "version": context.function_version}))
    return {}
