# Contributing

1. Read [docs/conventions.md](docs/conventions.md). Every stack follows it.
2. Keep each platform folder self-contained so it can be copied on its own.
3. Run `scripts/check.sh architectures/<case>/<platform>` before opening a pull request; CI runs the same gates
   on the folders you changed.
4. Accepted checkov findings are skipped inline, next to the resource, with the reason.
5. Never commit real account IDs, domains, tfvars or secrets. Use `acme`, `example.com` and `000000000000`.
6. Commits follow Conventional Commits (`feat(web-app/aws): …`, `fix(iam-keyless-ci/gcp): …`).
