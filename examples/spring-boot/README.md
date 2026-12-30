# Java 25 Spring Boot workspace

`debian-13-java-25` is an opt-in Debian 13 workspace with Git, Eclipse Temurin 25 and Maven. The default `debian-13` image and the Ubuntu image are unchanged. Maven uses the existing workspace HTTP proxy via `/etc/maven/settings.xml` and downloads from Maven Central. Its `~/.m2` is local to this workspace.

From the Baibysitter checkout, as your normal non-root operator:

```bash
b9r create debian-13-java-25 as javatest
tar -C examples/spring-boot -cf - . |
    b9r run --name javatest --as "$(id -un)" -- bash -ec '
        cd -- "/home/$(id -un)"
        mkdir -p spring-demo
        tar -xf - -C spring-demo
    '
b9r shell --name javatest
```

In the workspace:

```bash
cd ~/spring-demo
mvn -Dspring-boot.run.arguments=--server.address=0.0.0.0 spring-boot:run
```

In a second terminal outside the workspace:

```bash
b9r forward 8080:javatest:8080
```

Open [http://localhost:8080/hello](http://localhost:8080/hello) on a local Docker host; the response is `Hello from Java 25`. If Docker is remote, use its host address. Forwarding publishes on all IPv4 interfaces without authentication or encryption; use a trusted host and remove the rule with `b9r unforward 8080` when done.
