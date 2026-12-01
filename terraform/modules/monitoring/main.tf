# ==============================================================================
# 1. ALB 5XX MONITORING (SNS + Lambda)
# ==============================================================================

resource "aws_sns_topic" "alerts" {
  name = "${var.project_name}-monitoring-alerts"
}

resource "aws_sns_topic_subscription" "email_alert" {
  count     = var.alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_iam_role" "lambda_exec" {
  name = "${var.project_name}-monitoring-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_file = "${path.module}/lambda_function.py"
  output_path = "${path.module}/lambda_function.zip"
}

resource "aws_lambda_function" "monitoring" {
  filename         = data.archive_file.lambda_zip.output_path
  function_name    = "${var.project_name}-monitoring-handler"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "lambda_function.lambda_handler"
  runtime          = "python3.12"
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  timeout          = 30
}

resource "aws_lambda_permission" "sns_invoke" {
  statement_id  = "AllowExecutionFromSNS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.monitoring.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alerts.arn
}

resource "aws_sns_topic_subscription" "lambda_trigger" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.monitoring.arn
}

resource "aws_cloudwatch_metric_alarm" "alb_5xx_errors" {
  alarm_name          = "${var.project_name}-alb-5xx-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "HTTPCode_Target_5XX_Count"
  namespace           = "AWS/ApplicationELB"
  period              = 300
  statistic           = "Sum"
  threshold           = 5
  alarm_description   = "Triggers if the ALB sees more than 5 5xx errors in 5 minutes"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
  }
}

# ==============================================================================
# 2. SECURITY GROUP MONITORING (EventBridge + Lambda + CloudWatch)
# ==============================================================================

resource "aws_cloudwatch_event_rule" "sg_change_rule" {
  name        = "${var.project_name}-sg-change-rule"
  description = "Capture Security Group ingress/egress changes"

  event_pattern = jsonencode({
    source      = ["aws.ec2"]
    detail-type = ["AWS API Call via CloudTrail"]
    detail = {
      eventSource = ["ec2.amazonaws.com"]
      eventName = [
        "AuthorizeSecurityGroupIngress",
        "AuthorizeSecurityGroupEgress",
        "RevokeSecurityGroupIngress",
        "RevokeSecurityGroupEgress",
        "CreateSecurityGroup",
        "DeleteSecurityGroup"
      ]
    }
  })
}

resource "aws_iam_role" "sg_monitor_lambda_role" {
  name = "${var.project_name}-sg-monitor-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "sg_monitor_lambda_basic" {
  role       = aws_iam_role.sg_monitor_lambda_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "archive_file" "sg_monitor_zip" {
  type        = "zip"
  source_file = "${path.module}/lambda_sg_monitor.py"
  output_path = "${path.module}/lambda_sg_monitor.zip"
}

resource "aws_lambda_function" "sg_monitor" {
  filename         = data.archive_file.sg_monitor_zip.output_path
  function_name    = "${var.project_name}-sg-monitor"
  role             = aws_iam_role.sg_monitor_lambda_role.arn
  handler          = "lambda_sg_monitor.lambda_handler"
  runtime          = "python3.12"
  source_code_hash = data.archive_file.sg_monitor_zip.output_base64sha256
  timeout          = 10
}

resource "aws_lambda_permission" "allow_eventbridge_sg" {
  statement_id  = "AllowExecutionFromEventBridgeSG"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.sg_monitor.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.sg_change_rule.arn
}

resource "aws_cloudwatch_event_target" "sg_monitor_target" {
  rule      = aws_cloudwatch_event_rule.sg_change_rule.name
  target_id = "SGMonitorLambda"
  arn       = aws_lambda_function.sg_monitor.arn
}

# ==============================================================================
# 3. CLOUDWATCH VISUALIZATION & METRICS
# ==============================================================================

resource "aws_cloudwatch_log_group" "sg_monitor_logs" {
  name              = "/aws/lambda/${aws_lambda_function.sg_monitor.function_name}"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_metric_filter" "sg_change_filter" {
  name           = "${var.project_name}-sg-change-filter"
  log_group_name = aws_cloudwatch_log_group.sg_monitor_logs.name
  
  pattern = "SECURITY ALERT"

  metric_transformation {
    name          = "SecurityGroupChanges"
    namespace     = "AnagramApp/Security"
    value         = "1"
    default_value = "0" # <-- ADD THIS LINE
  }
}

# THE MISSING ALARM: Connects the SG changes to your SNS email notifications
resource "aws_cloudwatch_metric_alarm" "sg_change_alarm" {
  alarm_name          = "${var.project_name}-sg-change-alarm"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  metric_name         = aws_cloudwatch_log_metric_filter.sg_change_filter.metric_transformation[0].name
  namespace           = aws_cloudwatch_log_metric_filter.sg_change_filter.metric_transformation[0].namespace
  period              = 300
  statistic           = "Sum"
  threshold           = 1
  alarm_description   = "Alert: A Security Group was modified!"
  
  alarm_actions       = [aws_sns_topic.alerts.arn] 
  treat_missing_data = "notBreaching" # <-- ADD THIS LINE
}

resource "aws_cloudwatch_dashboard" "security_dashboard" {
  dashboard_name = "${var.project_name}-security-dashboard"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          metrics = [
            ["AnagramApp/Security", "SecurityGroupChanges"]
          ]
          view   = "timeSeries"
          region = "eu-central-1"
          title  = "Security Group Modifications Over Time"
          period = 300
          stat   = "Sum"
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 6
        width  = 12
        height = 6
        properties = {
          query = "SOURCE '/aws/lambda/${aws_lambda_function.sg_monitor.function_name}' | fields @timestamp, @message\n| filter @message like /SECURITY ALERT/\n| sort @timestamp desc\n| limit 20"
          region = "eu-central-1"
          title  = "Recent Security Alerts"
          view   = "table"
        }
      }
    ]
  })
}