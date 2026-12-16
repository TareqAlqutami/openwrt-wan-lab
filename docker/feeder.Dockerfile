FROM alpine:3.20

RUN apk add --no-cache iproute2 iptables iputils bash dnsmasq

COPY ./scripts/feeder_entrypoint.sh /scripts/feeder_entrypoint.sh
RUN chmod +x /scripts/feeder_entrypoint.sh

ENTRYPOINT ["/scripts/feeder_entrypoint.sh"]
