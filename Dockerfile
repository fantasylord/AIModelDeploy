FROM alpine:3.20

RUN apk add --no-cache docker-compose curl

COPY deploy/docker-compose.yml /opt/deploy/docker-compose.yml
COPY scripts/03_cloud_first_boot.sh /opt/deploy/scripts/03_cloud_first_boot.sh

RUN chmod +x /opt/deploy/scripts/03_cloud_first_boot.sh

WORKDIR /opt/deploy

CMD ["docker-compose", "up", "-d"]