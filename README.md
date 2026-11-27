# flask-app-on-amazon-ec2

A small Flask application running on a single Ubuntu 22.04 instance, with nginx
in front of it, a systemd service keeping it alive, and a firewall that only
allows the ports it needs.

Built as Project 2 of an AWS engineering series, where the brief was a hardened
Linux server on EC2.

![The status page served from the instance](docs/screenshots/status-page.png)

The screenshot above is from a live deployment on 27 November 2026, which ran
at `http://100.53.191.220` for about 40 minutes and was then torn down with
`./cleanup.sh`. The address no longer responds, and the instance, security
group, key pair and volume are gone from the account. The screenshot is the
record of it working.

## What it does

The app reports what the host is doing: hostname, instance id, availability
zone, private and public addresses, and the current time. Every value comes from
the EC2 instance metadata service on each request, so the page is a live check
that the instance, the app and the proxy are all behaving.

| Route | Returns |
|---|---|
| `/` | HTML status page |
| `/health` | `{"status": "healthy"}` with HTTP 200 |
| `/metrics` | JSON with timestamp, service name and hostname |

## Architecture

```
        visitor
           |
           v
   security group            port 80 open to the world
   (port 80, port 22)        port 22 open to your address only
           |
           v
   nginx on :80  ──proxy──▶  Flask on :8080
                             (systemd, user www-data)
                                    |
                                    v
                          instance metadata (IMDSv2)
```

Nothing listens on 443. The site is plain HTTP, and the security group says so.

## Repository layout

```
.
├── app.py            The Flask application, also runnable locally
├── requirements.txt  Pinned Python dependencies
├── user-data.sh      Ubuntu startup script, pastes into the console or runs via deploy.sh
├── deploy.sh         Creates the key pair, security group and instance
├── cleanup.sh        Terminates everything behind a confirmation gate
├── docs/
│   └── screenshots/  The status page as served from the instance
└── README.md
```

`user-data.sh` contains a copy of `app.py` so it can be pasted into the console
as a single script. `app.py` is the version to edit and run locally, and the two
need to stay in step.

## Running locally

```bash
python3 -m venv venv
source venv/bin/activate
pip install -r requirements.txt
python app.py
# open http://localhost:8080
```

Without the metadata service the page shows "not on EC2" and "none" for the
instance values, which is expected.

## Deploying

Requires the AWS CLI v2 with permission to manage EC2, and an Ubuntu 22.04 AMI
is looked up automatically from Canonical.

```bash
AWS_REGION=us-east-1 ./deploy.sh
```

What the script does:

1. Finds the newest Ubuntu 22.04 x86_64 AMI owned by Canonical.
2. Creates an RSA key pair and writes the private key to `flask-ec2-key.pem`
   with permissions `400`. Set `CREATE_KEY=0` to skip this.
3. Creates a security group allowing port 80 from anywhere and port 22 from your
   current public address, taken from `checkip.amazonaws.com`.
4. Launches a `t2.micro` with instance metadata tokens required, so IMDSv1 is
   refused and only token based calls work.
5. Passes `user-data.sh` as user data, then waits for the instance to be running
   and prints the public address.

Tag the resources you create with `Project`, `ManagedBy` and `Environment`, as
the script does, so a later teardown can find them.

### What the instance does on first boot

Installs Python, nginx and unattended upgrades, builds a virtual environment in
`/opt/webapp`, installs Flask, writes the app, configures nginx to proxy port 80
to 8080, registers a systemd unit running as `www-data`, and enables UFW with
only 22 and 80 allowed. The whole run logs to `/var/log/setup.log`.

### Checking on a slow start

```bash
aws ec2 get-console-output --instance-ids <id> --region us-east-1 --output text | tail -40
```

That shows the cloud init log, which is the fastest way to see whether the
startup script failed and why.

### Rehearsing the scripts without launching anything

Both scripts pick up `aws` from `PATH`, so a stub that logs its arguments and
prints canned responses lets you run them end to end for free. That is how the
two scripts here were checked before the real deployment: the stub recorded the
exact calls, `deploy.sh` wrote a correct `instance-info.txt`, and `cleanup.sh`
read it back, confirmed the parsed IDs and removed its local files. Nothing
reached AWS.

## Cost

This is not free forever, and it is worth being precise about.

| Item | Cost |
|---|---|
| `t2.micro` | Free for 750 hours a month for the first 12 months of the account |
| 8 GB gp3 root volume | Inside the 30 GB free allowance |
| Public IPv4 address | About $0.005 per hour, roughly $3.60 a month, billed whether or not anyone visits |

Stopping the instance releases the public address, which removes that charge.
There is no Elastic IP, so the address changes on the next start.

## Tearing down

```bash
./cleanup.sh
```

It reads `instance-info.txt`, asks you to type the instance id, then terminates
the instance, waits for it to disappear, deletes the security group after
retrying while the instance is still attached, and removes the key pair and
local files.

### Deployment record

The run this repository documents, verified with read only calls before and
after teardown:

| Item | Value |
|---|---|
| Region | `us-east-1`, availability zone `us-east-1c` |
| Instance | `i-087834f017a31b3ca`, `t2.micro`, Ubuntu 22.04.5 |
| AMI | `ami-012cadcb0ec2f554f` |
| Security group | `sg-093b055dd48443620`, 80 from anywhere, 22 from one address |
| Key pair | `flask-ec2-key`, RSA |
| Live checks | `/` 200 served by nginx 1.18.0, `/health` 200, `/metrics` 200 |
| Teardown | `2026-11-27 07:53:42 GMT`, instance terminated by the account owner |

After teardown the account showed no instance, volume, security group, key
pair or Elastic IP left from this project.

## Security decisions

| Decision | Reason |
|---|---|
| IMDSv2 required | Blocks the simplest metadata theft technique, a forged request from a web app |
| SSH limited to one address | Port 22 open to the world is how instances get brute forced |
| App runs as `www-data`, not root | A bug in the app cannot take over the host |
| App binds to 8080 | No privileged port, so no root needed to start it |
| UFW enabled with rules added first | Enabling UFW before its rules can lock you out of your own box |
| No IAM role attached | This build needs no AWS API access, so the instance gets no credentials at all |

The last one is deliberate. An instance with no role cannot call AWS APIs, so
there is nothing to steal. If you later want Session Manager or CloudWatch
metrics, attach a role with only those policies, not broad access.

## Known limits

- Single instance, single availability zone. Nothing survives the instance dying.
- Flask's development server sits behind nginx. It is fine for a demo and not
  fine for real traffic, which wants gunicorn or uwsgi.
- No TLS, so no HTTPS and no certificate.
- No IAM role, so no Session Manager and no CloudWatch agent.
