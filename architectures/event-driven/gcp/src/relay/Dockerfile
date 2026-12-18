# Built and deployed with: gcloud run jobs deploy <relay_job> --source src/relay --region <region>
FROM python:3.13-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY main.py .
USER 65532:65532
CMD ["python", "main.py"]
