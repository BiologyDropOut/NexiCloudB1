# Worker of the stress bench (phase 14): one container = one replica that the
# console starts and stops. Python standard library only.
FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7
COPY worker.py /app/worker.py
USER 65534:65534
EXPOSE 8080
# Traefik only routes to healthy containers: a new replica joins after its
# first successful check (every second while starting), a draining one
# (SIGTERM) leaves after 3 failed checks; it keeps serving 10 s meanwhile.
# The check costs a few ms of CPU: no Python process (see worker.py).
HEALTHCHECK --interval=2s --timeout=3s --retries=3 --start-period=15s --start-interval=1s \
  CMD ["sh", "-c", "test ! -e /dev/shm/draining && test $(( $(date +%s) - $(stat -c %Y /dev/shm/alive) )) -lt 6"]
CMD ["python", "-u", "/app/worker.py"]
