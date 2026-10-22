# A stand-in for a fresh Raspberry Pi: Debian bookworm (arm64 on Apple Silicon),
# sshd, and a sudo-capable `pi` user with this repo in its home directory.
FROM debian:bookworm

RUN apt-get update \
 && apt-get install -y --no-install-recommends openssh-server sudo curl ca-certificates git procps \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -m -s /bin/bash -G sudo pi \
 && echo 'pi ALL=(ALL) NOPASSWD:ALL' >/etc/sudoers.d/pi \
 && mkdir -p /run/sshd \
 && ssh-keygen -A

COPY --chown=pi:pi . /home/pi/claude-remote

EXPOSE 22
CMD ["/usr/sbin/sshd", "-D", "-e"]
