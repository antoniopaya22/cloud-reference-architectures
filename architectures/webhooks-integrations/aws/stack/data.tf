# The raw event inbox. One item per provider and event ID (pk = "<provider>#<webhook-id>"): the receiver's
# conditional put is the first line of defence against duplicates, and the item's status tells the processor
# whether the effect already happened. TTL deletes old events without consuming write capacity.
resource "aws_dynamodb_table" "inbox" {
  name                        = "${local.name}-inbox"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "pk"
  deletion_protection_enabled = var.deletion_protection

  attribute {
    name = "pk"
    type = "S"
  }

  ttl {
    enabled        = true
    attribute_name = "expires_at"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.stack.arn
  }
}
