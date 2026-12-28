FROM debian:13-slim

RUN useradd -u 1000 -m vinput

COPY ctx/ /usr/local/libexec/
RUN cp /usr/local/libexec/vinputd /usr/local/bin/vinputd \
 && cp /usr/local/libexec/vinputctl /usr/local/bin/vinputctl \
 && cp /usr/local/libexec/evread /usr/local/bin/evread \
 && cp /usr/local/libexec/jsread /usr/local/bin/jsread \
 && cp /usr/local/libexec/producer /usr/local/bin/producer \
 && chmod +x /usr/local/bin/* /usr/local/libexec/entrypoint.sh

ENV VINPUT_PRELOAD=/usr/local/libexec/libvinput-preload.so

USER 1000:1000
ENTRYPOINT ["/usr/local/libexec/entrypoint.sh"]