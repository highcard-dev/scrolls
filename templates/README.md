# Druid CLI templates

Each project here is a standalone Scroll source tree. Pushes to master
publish each directory to `artifacts.druid.gg/druid-team/template-<name>`
with the commit SHA and `latest` tags.

Run `druid init site --template static-web` or
`druid init counter --template shared-counter`. Validate the generated
`scroll/` directory before deploying. The counter demo exposes all routes
publicly and resets on restart.
