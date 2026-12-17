"""Service templates use guest DNS and named volumes. Never read Keychain values."""

import kiln_ci as ci


def entry(
    image,
    port,
    url,
    storage="",
    probe="",
    secret="",
    env=None,
    command=None,
    memory=512,
):
    return dict(
        image=image,
        port=port,
        endpoint=url,
        storage=storage,
        health=probe,
        secret=secret,
        environment=env or {},
        command=command or [],
        memory=memory,
    )


CATALOG = {
    "valkey": entry(
        "valkey/valkey:9-alpine",
        6379,
        "redis://valkey:6379",
        "/data",
        "valkey-cli ping",
    ),
    "redis": entry(
        "redis:8-alpine", 6379, "redis://redis:6379", "/data", "redis-cli ping"
    ),
    "postgres": entry(
        "postgres:17",
        5432,
        "postgresql://postgres@postgres:5432/postgres",
        "/var/lib/postgresql/data",
        "pg_isready -U postgres",
        "POSTGRES_PASSWORD",
    ),
    "pgvector": entry(
        "pgvector/pgvector:pg17",
        5432,
        "postgresql://postgres@pgvector:5432/postgres",
        "/var/lib/postgresql/data",
        "pg_isready -U postgres",
        "POSTGRES_PASSWORD",
    ),
    "mysql": entry(
        "mysql:8.4",
        3306,
        "mysql://root@mysql:3306",
        "/var/lib/mysql",
        "mysqladmin ping",
        "MYSQL_ROOT_PASSWORD",
        memory=1024,
    ),
    "mariadb": entry(
        "mariadb:11",
        3306,
        "mysql://root@mariadb:3306",
        "/var/lib/mysql",
        "healthcheck.sh --connect",
        "MARIADB_ROOT_PASSWORD",
        memory=1024,
    ),
    "rabbitmq": entry(
        "rabbitmq:4-management",
        5672,
        "amqp://kiln@rabbitmq:5672",
        "/var/lib/rabbitmq",
        "rabbitmq-diagnostics -q ping",
        "RABBITMQ_DEFAULT_PASS",
        {"RABBITMQ_DEFAULT_USER": "kiln"},
        memory=1024,
    ),
    "nats": entry(
        "nats:2-alpine",
        4222,
        "nats://nats:4222",
        "/data",
        command=["-js", "-sd", "/data"],
    ),
    "memcached": entry("memcached:1.6-alpine", 11211, "memcached:11211"),
    "mongodb": entry(
        "mongo:8",
        27017,
        "mongodb://kiln@mongodb:27017",
        "/data/db",
        "mongosh --quiet --eval db.adminCommand('ping')",
        "MONGO_INITDB_ROOT_PASSWORD",
        {"MONGO_INITDB_ROOT_USERNAME": "kiln"},
        memory=1024,
    ),
    "qdrant": entry(
        "qdrant/qdrant:latest", 6333, "http://qdrant:6333", "/qdrant/storage"
    ),
    "meilisearch": entry(
        "getmeili/meilisearch:latest",
        7700,
        "http://meilisearch:7700",
        "/meili_data",
        secret="MEILI_MASTER_KEY",
    ),
    "seaweedfs": entry(
        "chrislusf/seaweedfs:latest",
        8333,
        "http://seaweedfs:8333",
        "/data",
        command=["server", "-dir=/data", "-s3", "-ip=seaweedfs"],
    ),
    "kafka": entry(
        "apache/kafka:3.9.1",
        9092,
        "kafka:9092",
        "",
        "/opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --list",
        env={
            "KAFKA_NODE_ID": "1",
            "KAFKA_PROCESS_ROLES": "broker,controller",
            "KAFKA_LISTENERS": "PLAINTEXT://:9092,CONTROLLER://:9093",
            "KAFKA_ADVERTISED_LISTENERS": "PLAINTEXT://kafka:9092",
            "KAFKA_CONTROLLER_LISTENER_NAMES": "CONTROLLER",
            "KAFKA_CONTROLLER_QUORUM_VOTERS": "1@kafka:9093",
            "KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR": "1",
        },
        memory=2048,
    ),
}


def catalog():
    return [dict(name=k, **v) for k, v in CATALOG.items()]


# CI provides private connections and generates credentials for authenticated presets.
# Compose templates use a different grant model.
CI_PRESETS = {
    "postgres": ("postgres", CATALOG["postgres"]["image"]),
    "postgres:16": ("postgres", "postgres:16"),
    "pgvector": ("postgres", CATALOG["pgvector"]["image"]),
    "pgvector:16": ("postgres", "pgvector/pgvector:pg16"),
    "valkey": ("valkey", CATALOG["valkey"]["image"]),
    "redis": ("redis", CATALOG["redis"]["image"]),
    **{name: (name, CATALOG[name]["image"])
       for name in ("mysql", "mariadb", "rabbitmq", "mongodb", "nats", "memcached", "kafka")},
    "nginx": ("web", "nginx:alpine"),
}


def ci_probe(name, service, cache):
    """Probe known images only. Custom services retain the TCP contract."""
    image = service["image"]
    port = str(service["port"])
    if name == "postgres" and image.startswith(("postgres:", "pgvector/pgvector:pg")):
        env = service.get("env", {})
        user = env.get("POSTGRES_USER", "postgres")
        return ["pg_isready", "-h", "127.0.0.1", "-p", port, "-U", user,
                "-d", env.get("POSTGRES_DB", user)]
    if cache and image.startswith(("redis:", "valkey/valkey:")):
        return ["/bin/sh", "-ec", f'test "$({name}-cli -p {port} ping)" = PONG']
    if name in ("mysql", "mariadb", "rabbitmq", "mongodb") and image == CATALOG[name]["image"]:
        return {
            "mysql": ["mysqladmin", "ping", "-h", "127.0.0.1", "-P", port],
            "mariadb": ["healthcheck.sh", "--connect", "--innodb_initialized"],
            "rabbitmq": ["rabbitmq-diagnostics", "-q", "check_port_connectivity"],
            "mongodb": ["mongosh", "--quiet", "--host", "127.0.0.1", "--eval", "db.adminCommand('ping')"],
        }[name]
    return None


def preset_password(name, service):
    if name in ("mysql", "mariadb", "rabbitmq", "mongodb"):
        row = CATALOG[name]
        if service["image"] == row["image"]:
            return row["secret"]
    return None


def ci_services(presets, database=None, user=None):
    """Build a new pipeline service map without importing saved project settings."""
    import re

    result = {}
    for preset in presets:
        ci.check(isinstance(preset, str) and preset in CI_PRESETS, "Unknown CI service preset.")
        name, image = CI_PRESETS[preset]
        ci.check(name not in result, f"Choose only one {name} service.")
        if name == "web":
            result[name] = dict(image=image, port=80)
            continue
        row = CATALOG[name]
        result[name] = dict(image=image, port=row["port"], memory=row["memory"])
        if row["environment"]:
            result[name]["env"] = row["environment"].copy()
    for key, value in (("POSTGRES_DB", database), ("POSTGRES_USER", user)):
        if value is not None:
            ci.check("postgres" in result, "Choose a PostgreSQL or pgvector service first.")
            ci.check(re.fullmatch(r"[a-z_][a-z0-9_]{0,62}", value),
                     "Use a lowercase PostgreSQL identifier of up to 63 characters.")
            result["postgres"].setdefault("env", {})[key] = value
    return result


def template(name, persistent=False, reference=""):
    ci.check(name in CATALOG, "Choose a service from service list.")
    row = CATALOG[name]
    spec = dict(image=row["image"], expose=[row["port"]], mem_limit=f"{row['memory']}m")
    doc = dict(services={name: spec})
    if row["command"]:
        spec["command"] = row["command"]
    if row["environment"]:
        spec["environment"] = row["environment"]
    if row["secret"]:
        secret = reference or "dev/" + name
        binding = {row["secret"]: secret}
        ci.secret_bindings(dict(secrets=binding))
        spec["x-kiln"] = dict(secrets=binding)
    else:
        ci.check(not reference, "This preset does not consume a password.")
    if row["health"]:
        spec["healthcheck"] = dict(
            test=["CMD", *row["health"].split()], interval="5s", retries=20
        )
    if persistent:
        ci.check(row["storage"], "This preset uses a disposable disk.")
        volume = name + "-data"
        spec["volumes"] = [volume + ":" + row["storage"]]
        doc["volumes"] = {volume: {}}
    return doc
