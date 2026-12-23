#!/usr/bin/env bash
# Builds the production image, starts it and checks that it serves the built site.
set -euo pipefail

cd "$(dirname "$0")/.."

image_tag="watch-dominion:smoke-test"
container_name="watch-dominion-smoke-test"
app_url="https://smoke-test.example"

cleanup() {
  docker rm --force "$container_name" > /dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "FAIL: $1" >&2
  docker logs "$container_name" >&2 || true
  exit 1
}

docker build --tag "$image_tag" --build-arg VITE_APP_URL="$app_url" .

cleanup
docker run --detach --name "$container_name" --publish 127.0.0.1::80 "$image_tag" > /dev/null
base_url="http://$(docker port "$container_name" 80/tcp | head -n 1)"

health_status="starting"
for _ in $(seq 1 30); do
  health_status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}}' "$container_name")"
  if [ "$health_status" != "starting" ]; then
    break
  fi
  sleep 2
done
if [ "$health_status" != "healthy" ]; then
  fail "container health is '$health_status', expected 'healthy'"
fi
echo "Container is healthy at $base_url"

home_page="$(curl --silent --show-error --fail "$base_url/")" || fail "GET / did not return 200"
if ! grep -q "<title>Watch Dominion" <<< "$home_page"; then
  fail "home page has no Watch Dominion title"
fi
if ! grep -q "<link rel=\"canonical\" href=\"$app_url/\"" <<< "$home_page"; then
  fail "home page canonical URL does not use VITE_APP_URL from the build"
fi

script_path="$(grep -o '/assets/index-[^"]*\.js' <<< "$home_page" | head -n 1 || true)"
if [ -z "$script_path" ]; then
  fail "home page does not reference a built JavaScript bundle"
fi
script_type="$(curl --silent --output /dev/null --write-out '%{http_code} %{content_type}' "$base_url$script_path")"
if [ "$script_type" != "200 application/javascript" ]; then
  fail "GET $script_path returned '$script_type'"
fi

cache_control() {
  curl --silent --output /dev/null --write-out '%header{cache-control}' "$base_url$1"
}
if [ "$(cache_control /)" != "no-cache" ]; then
  fail "GET / has no 'no-cache' header"
fi
if [ "$(cache_control "$script_path")" != "public, max-age=31536000, immutable" ]; then
  fail "GET $script_path has no long cache header"
fi

robots_status="$(curl --silent --output /dev/null --write-out '%{http_code}' "$base_url/robots.txt")"
if [ "$robots_status" != "200" ]; then
  fail "GET /robots.txt returned $robots_status"
fi

missing_status="$(curl --silent --output /dev/null --write-out '%{http_code}' "$base_url/missing-page")"
if [ "$missing_status" != "404" ]; then
  fail "GET /missing-page returned $missing_status, expected 404"
fi

echo "Smoke test passed (bundle $script_path)"
