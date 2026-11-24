locals {
  db_name   = "orders"
  db_family = "aurora-postgresql${split(".", var.db_engine_version)[0]}"

  # PostgreSQL roles created by db/bootstrap.py, one per component, each with its own secret.
  db_roles = toset(["orders", "relay"])
}

# --- Aurora PostgreSQL Serverless v2 with the Data API ----------------------------

resource "aws_db_subnet_group" "main" {
  name       = "${local.name}-db"
  subnet_ids = aws_subnet.private[*].id
}

# No rules: the Data API does not go through the VPC. Add an ingress rule from a bastion or migration
# task security group if you need psql access.
resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "Aurora PostgreSQL; reached only through the RDS Data API"
  vpc_id      = aws_vpc.main.id
}

resource "aws_rds_cluster_parameter_group" "main" {
  name        = "${local.name}-db"
  family      = local.db_family
  description = "TLS required, slow queries and DDL logged"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  parameter {
    name  = "log_statement"
    value = "ddl" # db/bootstrap.py sends SCRAM verifiers, never passwords, so DDL logs hold no secret
  }
  parameter {
    name  = "log_min_duration_statement"
    value = "1000" # ms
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
  # It is for db/bootstrap.py and break-glass only; the functions use their own roles.
  master_username               = "dbadmin"
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.stack.arn

  # The RDS Data API: SQL over HTTPS, authorised with IAM + a Secrets Manager secret. No VPC for the functions.
  enable_http_endpoint                = true
  iam_database_authentication_enabled = true # for people connecting with psql through a bastion

  db_subnet_group_name            = aws_db_subnet_group.main.name
  vpc_security_group_ids          = [aws_security_group.db.id]
  db_cluster_parameter_group_name = aws_rds_cluster_parameter_group.main.name

  storage_encrypted = true
  kms_key_id        = aws_kms_key.stack.arn

  serverlessv2_scaling_configuration {
    min_capacity             = var.db_min_acu
    max_capacity             = var.db_max_acu
    seconds_until_auto_pause = var.db_min_acu == 0 ? 300 : null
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
  # checkov:skip=CKV2_AWS_8:Aurora's continuous backups (backup_retention_period) give point-in-time recovery; add AWS Backup for cross-account/region copies.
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

# --- one database login per component ------------------------------------------
# The Data API authenticates with a Secrets Manager secret. Each function gets its own PostgreSQL role and
# secret, so the orders function cannot mark events as published and the relay cannot create orders.
# The password is ephemeral and written with a write-only argument: it never reaches the state.

ephemeral "random_password" "db_role" {
  for_each = local.db_roles

  length  = 48
  special = false
}

resource "aws_secretsmanager_secret" "db_role" {
  for_each = local.db_roles

  name                    = "${local.name}/db/${each.key}"
  description             = "PostgreSQL login of the ${each.key} function (created by db/bootstrap.py)"
  kms_key_id              = aws_kms_key.stack.arn
  recovery_window_in_days = 7

  # checkov:skip=CKV2_AWS_57:Rotated by bumping db_password_version and re-running db/bootstrap.py; a rotation Lambda would need VPC access to the database.
}

resource "aws_secretsmanager_secret_version" "db_role" {
  for_each = local.db_roles

  secret_id = aws_secretsmanager_secret.db_role[each.key].id
  secret_string_wo = jsonencode({
    engine   = "postgres"
    username = each.key
    password = ephemeral.random_password.db_role[each.key].result
    dbname   = local.db_name
  })
  secret_string_wo_version = var.db_password_version
}
