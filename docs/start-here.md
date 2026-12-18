# Start here without a cloud account

Use case 02, **Serverless API**, to see what the reference architectures check before anything is deployed.
You can read this example without installing Terraform or signing in to AWS.

1. Open the [AWS implementation](../architectures/serverless-api/aws/) to see the folders for the stack and its environments.
2. Open the [mock test file](../architectures/serverless-api/aws/stack/tests/stack.tftest.hcl) and find
   `run "names_follow_convention"`. With the sample project `acme` and environment `dev`, this test checks
   that the Terraform plan names the Lambda function `acme-dev-api` and the DynamoDB table `acme-dev-items`.
3. Read the [Serverless API design page](https://antoniopaya22.github.io/en/architecture/serverless-api/)
   to see how this implementation fits the overall design and compare it with the other platforms.

**Validated is not deployed.** This test checks a plan using a mock AWS provider. It does not create a
Lambda function or a DynamoDB table. For example, it cannot tell you whether your real AWS account has
enough Lambda concurrency quota in your chosen region to deploy the configured function.
