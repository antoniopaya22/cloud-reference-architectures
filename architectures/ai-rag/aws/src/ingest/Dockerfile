# Lambda container image (arm64): docker build --platform linux/arm64 --provenance=false -t <repo>:<tag> .
FROM public.ecr.aws/lambda/python:3.13

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt --target "${LAMBDA_TASK_ROOT}"

# RDS certificate bundle: the connection verifies the database's certificate (sslmode=verify-full).
ADD --chmod=644 https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem /opt/rds-ca.pem
COPY handler.py "${LAMBDA_TASK_ROOT}/"

CMD ["handler.handler"]
