# Vector store: Aurora PostgreSQL Serverless v2 with pgvector. Text, embedding and the groups allowed to see each
# chunk live in the same row, so the permission filter is part of the similarity query (src/db/schema.sql).
# The workloads log in with IAM authentication as two different roles; nothing has a database password.

locals {
  db_family = "aurora-postgresql${split(".", var.db_engine_version)[0]}"
}

resource "aws_db_subnet_group" "main" {
  name       = "${local.name}-db"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "Aurora PostgreSQL, reachable from the orchestrator and ingestion only"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "db" {
  for_each = {
    orchestrator = aws_security_group.orchestrator.id
    ingest       = aws_security_group.ingest.id
  }

  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from the ${each.key}"
  referenced_security_group_id = each.value
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_rds_cluster_parameter_group" "main" {
  name        = "${local.name}-db"
  family      = local.db_family
  description = "TLS required, slow queries and DDL logged, statements never logged with values"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  parameter {
    name  = "log_statement"
    value = "ddl" # not "all": questions and chunks would end up in the logs
  }
  parameter {
    name  = "log_min_duration_statement"
    value = "2000" # ms
  }
}

# Created here so it is encrypted with the stack key and has a retention (RDS would create it without either).
resource "aws_cloudwatch_log_group" "db" {
  name              = "/aws/rds/cluster/${local.name}-db/postgresql"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_rds_cluster" "main" {
  cluster_identifier = "${local.name}-db"
  engine             = "aurora-postgresql"
  engine_mode        = "provisioned" # Serverless v2 instances run in a provisioned cluster
  engine_version     = var.db_engine_version
  database_name      = local.db_name

  # The master password is generated and rotated by RDS in Secrets Manager: it never exists in Terraform.
  # Only an administrator uses it, once, to run src/db/schema.sql through the Data API.
  master_username               = "dbadmin"
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.stack.arn

  iam_database_authentication_enabled = true
  enable_http_endpoint                = true # Data API: schema bootstrap from a laptop or CI without network access to the VPC

  db_subnet_group_name            = aws_db_subnet_group.main.name
  vpc_security_group_ids          = [aws_security_group.db.id]
  db_cluster_parameter_group_name = aws_rds_cluster_parameter_group.main.name

  storage_encrypted = true
  kms_key_id        = aws_kms_key.stack.arn

  serverlessv2_scaling_configuration {
    min_capacity             = var.db_min_acu
    max_capacity             = var.db_max_acu
    seconds_until_auto_pause = var.db_min_acu == 0 ? 1800 : null
  }

  backup_retention_period         = var.db_backup_retention_days
  copy_tags_to_snapshot           = true
  deletion_protection             = var.deletion_protection
  skip_final_snapshot             = !var.deletion_protection
  final_snapshot_identifier       = var.deletion_protection ? "${local.name}-db-final" : null
  enabled_cloudwatch_logs_exports = ["postgresql"]
  auto_minor_version_upgrade      = true

  depends_on = [aws_cloudwatch_log_group.db]

  # checkov:skip=CKV_AWS_139:Deletion protection follows var.deletion_protection (default on, off only in dev).
  # checkov:skip=CKV2_AWS_8:Aurora's continuous backups (backup_retention_period) give point-in-time recovery; the index can also be rebuilt from the documents.
}

resource "aws_rds_cluster_instance" "main" {
  count = var.db_instances

  identifier                            = "${local.name}-db-${count.index + 1}"
  cluster_identifier                    = aws_rds_cluster.main.id
  instance_class                        = "db.serverless"
  engine                                = aws_rds_cluster.main.engine
  engine_version                        = aws_rds_cluster.main.engine_version
  db_subnet_group_name                  = aws_db_subnet_group.main.name
  publicly_accessible                   = false
  auto_minor_version_upgrade            = true
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.stack.arn
  performance_insights_retention_period = 7

  # checkov:skip=CKV_AWS_118:Enhanced Monitoring needs its own IAM role; Performance Insights and CloudWatch metrics cover the sample. Enable it in prod if you need OS-level metrics.
}
