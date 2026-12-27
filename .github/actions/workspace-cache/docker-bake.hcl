# CI-only parallel import. Keep the scopes identical to the trusted main seed.
group "both" {
  targets = ["debian", "ubuntu"]
}

target "_bootstrap" {
  context = "images"
  target  = "bootstrap"
  output  = ["type=image"]
}

target "debian" {
  inherits   = ["_bootstrap"]
  dockerfile = "debian-13/Dockerfile"
  tags       = ["b9r-ci-bootstrap:debian-13"]
  cache-from = ["type=gha,version=2,scope=b9r-bootstrap-debian-13-amd64"]
}

target "ubuntu" {
  inherits   = ["_bootstrap"]
  dockerfile = "ubuntu-24.04/Dockerfile"
  tags       = ["b9r-ci-bootstrap:ubuntu-24.04"]
  cache-from = ["type=gha,version=2,scope=b9r-bootstrap-ubuntu-24.04-amd64"]
}
