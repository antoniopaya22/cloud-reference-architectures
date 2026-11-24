# Status and extracted text per file. On-demand, PITR, the stack key; records still `pending` carry an
# expires_at and DynamoDB's TTL removes them when no upload ever arrives.
resource "aws_dynamodb_table" "files" {
  name                        = "${local.name}-files"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "file_id"
  deletion_protection_enabled = var.deletion_protection

  attribute {
    name = "file_id"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.stack.arn
  }
}
