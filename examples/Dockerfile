FROM debian:trixie-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends apache2 \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /var/run/apache2 /var/lock/apache2 \
 && echo 'ServerName localhost' > /etc/apache2/conf-available/servername.conf \
 && a2enconf servername \
 && ln -sf /dev/stdout /var/log/apache2/access.log \
 && ln -sf /dev/stderr /var/log/apache2/error.log

EXPOSE 80

RUN mkdir /var/www/html/examples
RUN mkdir /var/www/html/css

COPY app-fargatestack-docs.css /var/www/html/css

COPY examples.tar.gz /
RUN tar xfvz examples.tar.gz -C /var/www/html

# apache shuts down gracefully on SIGWINCH
STOPSIGNAL SIGWINCH

RUN printf 'AddDefaultCharset UTF-8\nAddCharset UTF-8 .md .css .js\n' \
      > /etc/apache2/conf-available/utf8.conf \
 && a2enconf utf8

CMD ["/bin/sh", "-c", ". /etc/apache2/envvars && exec apache2 -D FOREGROUND"]
