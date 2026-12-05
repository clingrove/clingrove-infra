# Messaging (RabbitMQ)

How services send each other messages, and how each one gets its RabbitMQ user.
Part of the [clingrove-infra docs](../overview.md).

New to RabbitMQ? Read [Basics](basics.md) first.

## Pages in this folder

| Page | What's in it |
|---|---|
| [Basics](basics.md) | From zero: exchange, routing key, binding, queue, ack, retry and dead-letter queues, vhost, one event start to end |
| [Overview](README.md) (this page) | What RabbitMQ does here and its container |
| [Users](users.md) | The users file, and one user followed from start to end |
| [Looking inside and changing](changes.md) | The management page, changing a password, adding a service |

## On this page

- [What RabbitMQ does here](#what-rabbitmq-does-here)

## What RabbitMQ does here

RabbitMQ carries **events** between services. A service publishes an event when
something changes, for example tenant-admin after an organisation is updated, and other
services that care receive it. Neither side has to be up at the same moment: RabbitMQ
keeps the message until it's read.

| | |
|---|---|
| Container | `rabbitmq`, image `rabbitmq:4.4.1-management` |
| Ports | `127.0.0.1:5672` for services (AMQP), `127.0.0.1:15672` for the management page |
| Data | Volume `clingrove_rabbitmq`, kept across restarts |
| vhost | `clingrove`: the one space all Clingrove messages live in. New queues default to the *quorum* type: durable, and replicated once there are several RabbitMQ nodes. |
| Started by | `make up`, `make up-obs`, `make up-apps` |
