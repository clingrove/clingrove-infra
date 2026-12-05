# Messaging (RabbitMQ): Basics

What a message broker is and every RabbitMQ word you'll meet, from zero, with this
stack's real exchanges and queues as examples. Read this first if the rest of
[Messaging](README.md) is confusing. Part of the [clingrove-infra docs](../overview.md).

**Contents**

- [1. Why a message broker](#1-why-a-message-broker)
- [2. The words, on one picture](#2-the-words-on-one-picture)
- [3. Message and event](#3-message-and-event)
- [4. Publisher and consumer](#4-publisher-and-consumer)
- [5. Exchange](#5-exchange)
- [6. Routing key and binding](#6-routing-key-and-binding)
- [7. Queue](#7-queue)
- [8. Acknowledging a message](#8-acknowledging-a-message)
- [9. When handling fails: retry and dead-letter queues](#9-when-handling-fails-retry-and-dead-letter-queues)
- [10. Connecting: AMQP, vhost, user, permissions](#10-connecting-amqp-vhost-user-permissions)
- [11. One event, start to end](#11-one-event-start-to-end)
- [12. Names in this stack](#12-names-in-this-stack)
- [13. See it yourself](#13-see-it-yourself)

## 1. Why a message broker

Services can talk in two ways:

| | Direct call (HTTP) | Message through RabbitMQ |
|---|---|---|
| Like | A phone call | A letter through the post office |
| The other side must be up | Yes, right now | No: the message waits until it's read |
| The sender waits for the answer | Yes | No: it posts and carries on |
| The sender knows who receives it | Yes, one service | No: anyone interested can receive it |

**RabbitMQ is the post office**, called a *message broker*. Clingrove uses it to tell
other services that *something happened*, e.g. "a user's access changed". Questions
that need an answer now still go by HTTP.

## 2. The words, on one picture

```mermaid
flowchart LR
  P["Publisher<br/>tenant-admin"]
  subgraph RMQ["RabbitMQ · vhost clingrove"]
    X{{"Exchange<br/>clingrove.tenant-admin"}}
    Q1[["Queue<br/>….user-invite-requested"]]
    Q2[["Queue<br/>….user-access-changed"]]
  end
  C1["Consumer"]
  C2["Consumer"]

  P -->|"1 · publish<br/>key: user.invite-requested"| X
  X -->|"2 · binding<br/>user.invite-requested"| Q1
  X -.->|"binding<br/>user.access-changed"| Q2
  Q1 -->|"3 · deliver"| C1
  Q2 -.-> C2
  C1 -->|"4 · ack"| Q1
```

1. **Publish.** The publisher sends a message to an **exchange**, with a label called the
   **routing key**.
2. **Route.** The exchange compares the key with its **bindings**, and puts a copy in
   every **queue** whose binding matches. Here only the first queue matches.
3. **Deliver.** The queue keeps the message until a **consumer** takes it.
4. **Acknowledge.** The consumer says "done", and the queue deletes the message.

The sections below explain each word.

## 3. Message and event

A **message** is a small piece of data, usually JSON, plus a few headers. In Clingrove a
message is an **event**: a statement about the past, named in the past tense.

```text
routing key:  user.invite-requested
body:         {"userId": "…", "orgId": "…", …}
```

An event says what happened, not what to do. Whoever receives it decides what to do.

## 4. Publisher and consumer

| Word | Meaning | In this stack |
|---|---|---|
| **Publisher** (producer) | The service that sends a message | tenant-admin, when a user is invited, logs in, or their access or centres change |
| **Consumer** | The service that receives messages from a queue | The service that owns the queue, here tenant-admin itself |

A service can be both. The publisher never knows who consumes, and doesn't need to.

## 5. Exchange

An **exchange** is RabbitMQ's sorting desk. Publishers never write to a queue directly:
they hand the message to an exchange, which decides which queues get a copy.

Each Clingrove service that publishes has **one exchange**, named
`clingrove.<service>`, e.g. `clingrove.tenant-admin`.

Exchanges come in kinds. You'll see these names:

| Type | Sends a copy to | Used here |
|---|---|---|
| **topic** | Every queue whose binding pattern matches the routing key | Yes: `clingrove.tenant-admin` |
| **direct** | Every queue whose binding equals the routing key exactly | Only RabbitMQ's built-in ones |
| **fanout** | Every bound queue, whatever the key | Only RabbitMQ's built-in ones |

The `amq.*` exchanges, and one with an empty name (the **default exchange**), are
built in to every vhost. Ignore them.

## 6. Routing key and binding

The **routing key** is the label on a message, e.g. `user.invite-requested`. It's words
separated by dots.

A **binding** is a rule joining an exchange to a queue: *"send messages whose key
matches this to that queue"*. On a topic exchange the pattern can use wildcards:

| Binding pattern | Matches |
|---|---|
| `user.invite-requested` | Only that key |
| `user.*` | One word after `user.`: `user.invite-requested`, `user.access-changed` … |
| `user.#` | Zero or more words after `user.` |

The real bindings today:

| Exchange | Routing key | Queue |
|---|---|---|
| `clingrove.tenant-admin` | `user.invite-requested` | `tenant-admin.tenant-admin.user-invite-requested` |
| `clingrove.tenant-admin` | `user.login-requested` | `tenant-admin.tenant-admin.user-login-requested` |
| `clingrove.tenant-admin` | `user.access-changed` | `tenant-admin.tenant-admin.user-access-changed` |
| `clingrove.tenant-admin` | `user.centers-changed` | `tenant-admin.tenant-admin.user-centers-changed` |

If no binding matches, the message is dropped. If two queues match, each gets its own
copy.

## 7. Queue

A **queue** is a mailbox. Messages wait in it, in order, until a consumer takes them.

- **Each consumer has its own queue.** If two services want the same event, each binds
  its own queue, and each gets a copy.
- **A queue belongs to its consumer.** The consumer creates it and its bindings when it
  starts. This repo creates no queues or exchanges, only users.

**Quorum queue.** All Clingrove queues are of type *quorum*: RabbitMQ writes their
messages to disk, so they survive a restart. With several RabbitMQ servers (later, not
in dev) they're also copied between servers. In dev there's one server.

**Durable.** A durable queue or exchange is still there after RabbitMQ restarts. Quorum
queues always are.

## 8. Acknowledging a message

When a consumer gets a message, RabbitMQ doesn't delete it yet. It waits for an answer:

| Consumer answers | RabbitMQ |
|---|---|
| **ack**: done | Deletes the message |
| **nack** or **reject**: failed | Puts it back, or sends it on (next section) |
| Nothing: the consumer crashed or lost its connection | Puts it back, for another try |

So a message is never lost because a consumer crashed halfway.

## 9. When handling fails: retry and dead-letter queues

Sometimes handling fails for a moment, e.g. a database is briefly down. Retrying at once
would fail again, so tenant-admin's queues come with helpers. For the
`user-invite-requested` queue:

```mermaid
flowchart LR
  X{{"exchange"}} --> Q[["main queue<br/>…user-invite-requested"]]
  Q --> C["consumer"]
  C -->|"1 · fails"| R1[["retry queue<br/>…retry.10s"]]
  R1 -->|"2 · after 10 s"| Q
  C -.->|"or a later retry"| R2[["…retry.300s"]]
  R2 -.->|"after 300 s"| Q
  Q -->|"3 · delivered 10 times"| D[["dead-letter queue<br/>…user-invite-requested.dlq"]]
```

1. **The consumer fails, and moves the message to a retry queue.** Nobody reads a retry
   queue: messages just wait there.
2. **After the wait** (`x-message-ttl`, here 10 000 ms), RabbitMQ sends the message back
   to the main queue for another try. This is **dead-lettering**: when a message expires,
   RabbitMQ sends it to the queue set as `x-dead-letter-routing-key`.
3. **After 10 deliveries** (`x-delivery-limit: 10`), RabbitMQ gives up and moves it to
   the **dead-letter queue (DLQ)**, ending `.dlq`. It stays there for a person to look
   at. A message in a DLQ means something needs attention.

| Queue name ends with | What it is |
|---|---|
| *(nothing)* | The main queue: the consumer reads it |
| `.retry.10s`, `.retry.60s`, `.retry.300s` | A waiting room: back to the main queue after 10 s, 60 s or 300 s |
| `.dlq` | Gave up: kept for a person to look at |

Which retry queue a failure goes to is decided by tenant-admin's code. RabbitMQ only
holds the message and sends it back.

## 10. Connecting: AMQP, vhost, user, permissions

| Word | Meaning | In this stack |
|---|---|---|
| **AMQP** | The language services use to talk to RabbitMQ | Port `5672`, address `rabbitmq:5672` from containers |
| **Connection** | One open link from a service to RabbitMQ | One per service, kept open |
| **Channel** | A lane inside a connection; work happens on channels | Opened by the service's library; you won't set these |
| **vhost** (virtual host) | A separate space inside RabbitMQ, with its own exchanges, queues and permissions | One: `clingrove` |
| **User** | A login to RabbitMQ | `<service>_svc` per service, e.g. `tenant_admin_svc`, plus `clingrove_admin` |
| **Permissions** | What a user may do in a vhost: *configure* (create exchanges and queues), *write* (publish), *read* (consume) | Every user may do all three in `clingrove`, and nothing elsewhere |
| **Tag** | A user's role in the management page | `clingrove_admin` is `administrator`; service users have none, so they can't use the page |
| **Management page** | RabbitMQ's web page: queues, messages, connections | <http://127.0.0.1:15672>, log in as `clingrove_admin` |

To connect, a service needs four things: **address** `rabbitmq:5672`, **vhost**
`clingrove`, **user** `<service>_svc`, and **password** from `secrets/mq_<service>`. Where
the users come from: [Users](users.md).

There's no `guest` user: RabbitMQ skips it when its users are loaded from a file.

## 11. One event, start to end

An organisation admin invites a new user:

```mermaid
sequenceDiagram
  autonumber
  participant TA as tenant-admin (publisher)
  participant X as exchange clingrove.tenant-admin
  participant Q as queue …user-invite-requested
  participant C as tenant-admin (consumer)

  TA->>X: publish, key user.invite-requested
  X->>Q: binding matches: copy into the queue
  Note over Q: waits, on disk, until read
  Q->>C: deliver
  C->>C: create the Keycloak login if needed, ask Keycloak to email the invite
  C->>Q: ack
  Note over Q: message deleted
```

1. **Publish.** tenant-admin saves the invitation, then publishes an event to its
   exchange with the key `user.invite-requested`.
2. **Route.** The exchange finds the binding with that key and copies the message into
   the queue.
3. **Deliver.** The queue hands the message to its consumer. Here that's tenant-admin
   itself: it publishes and consumes, so the slow part (calling Keycloak) happens
   after the admin's request has already returned.
4. **Handle.** The consumer (`KeycloakSyncConsumer` in tenant-admin) makes sure the user
   has a Keycloak login, then asks Keycloak to send the invitation email.
5. **Ack.** It tells RabbitMQ it's done, and the message is deleted. If step 4 failed,
   the message goes the retry route in [section 9](#9-when-handling-fails-retry-and-dead-letter-queues).

## 12. Names in this stack

| Thing | Pattern | Example |
|---|---|---|
| Exchange | `clingrove.<publisher>` | `clingrove.tenant-admin` |
| Routing key | `<thing>.<what-happened>` | `user.invite-requested` |
| Queue | `<consumer>.<publisher>.<event>` | `tenant-admin.tenant-admin.user-invite-requested` |
| Retry queue | `<queue>.retry.<wait>` | `….user-invite-requested.retry.10s` |
| Dead-letter queue | `<queue>.dlq` | `….user-invite-requested.dlq` |
| User | `<service key>_svc` | `tenant_admin_svc` |

## 13. See it yourself

While the stack runs, from cmd, PowerShell or Git Bash:

```text
docker compose exec rabbitmq rabbitmqctl list_users
docker compose exec rabbitmq rabbitmqctl list_exchanges -p clingrove name type
docker compose exec rabbitmq rabbitmqctl list_bindings -p clingrove source_name routing_key destination_name
docker compose exec rabbitmq rabbitmqctl list_queues -p clingrove name type messages consumers
```

In the last one, `messages` is how many are waiting and `consumers` how many services
are reading. A `.dlq` with `messages` above 0 needs a look.

Or open the management page, <http://127.0.0.1:15672>, as `clingrove_admin` (password in
`secrets/mq_admin`): **Exchanges**, **Queues** and **Connections** show the same, and a
queue's page has **Get messages** to look at one.
