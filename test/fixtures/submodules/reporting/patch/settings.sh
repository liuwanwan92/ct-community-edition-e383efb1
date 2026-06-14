#!/usr/bin/env bash
# Stub of reporting/patch/settings.sh — sourced unconditionally by the parent zebrunner.sh
# (line `source reporting/patch/settings.sh`). The real file prompts for / generates credentials;
# this stub sets FIXED, deterministic values so repeated setup runs converge byte-for-byte and no
# random data leaks into assertions. No prompts, no RNG, no Docker.

set_reporting_settings() {
  export ZBR_TOKEN_SIGNING_SECRET="test_token_secret"
  export ZBR_CRYPTO_SALT="test_salt"
  export ZBR_IAM_POSTGRES_PASSWORD="test_iam_pg"
  export ZBR_POSTGRES_PASSWORD="test_pg"
  export ZBR_RABBITMQ_USER="${ZBR_RABBITMQ_USER:-admin}"
  export ZBR_RABBITMQ_PASSWORD="test_rmq"
  export ZBR_REDIS_PASSWORD="test_redis"
  export ZBR_GITHUB_HOST="${ZBR_GITHUB_HOST:-github.com}"
}

set_aws_storage_settings() {
  export ZBR_STORAGE_ENDPOINT_PROTOCOL="${ZBR_STORAGE_ENDPOINT_PROTOCOL:-http}"
  export ZBR_STORAGE_ENDPOINT_HOST="${ZBR_STORAGE_ENDPOINT_HOST:-minio:9000}"
  export ZBR_STORAGE_REGION="${ZBR_STORAGE_REGION:-us-west-1}"
  export ZBR_STORAGE_BUCKET="${ZBR_STORAGE_BUCKET:-zebrunner}"
  export ZBR_STORAGE_ACCESS_KEY="${ZBR_STORAGE_ACCESS_KEY:-testkey}"
  export ZBR_STORAGE_SECRET_KEY="${ZBR_STORAGE_SECRET_KEY:-testsecret}"
  export ZBR_STORAGE_AGENT_KEY="${ZBR_STORAGE_AGENT_KEY:-testagentkey}"
  export ZBR_STORAGE_TENANT="${ZBR_STORAGE_TENANT:-}"
}
