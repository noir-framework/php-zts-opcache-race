# PHP from php.net's source tarball: thread-safe (ZTS), with the embed SAPI (libphp) and debug symbols. OPcache is
# built in since PHP 8.5. Then the reproducer (repro.c), linked against that libphp.
#
#   docker build -t php-zts-opcache-race .                          PHP as released
#   docker build --build-arg FIX=1 -t php-zts-opcache-race:fix .    with fix.patch (the table built at startup)
#   docker build --build-arg PHP_VERSION=8.4.28 --build-arg PHP_SHA256=0c8ec360e5dd8154f270b2fd50cd44ecc824e6ee39c85f911312b80d4daecd72 \
#       -t php-zts-opcache-race:8.4 .
FROM debian:bookworm-slim

ARG PHP_VERSION=8.5.13
ARG PHP_SHA256=607602acaf0c3061818e9916ec44a058e8b3d43959a83862b9cd3ec7bf5b785f
ARG FIX=0

RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends build-essential pkg-config bison re2c libxml2-dev libsqlite3-dev \
        curl ca-certificates xz-utils patch gdb > /dev/null \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /usr/src
RUN curl -fsSL -o php.tar.xz "https://www.php.net/distributions/php-${PHP_VERSION}.tar.xz" \
    && echo "${PHP_SHA256}  php.tar.xz" | sha256sum -c - \
    && tar -xf php.tar.xz && mv "php-${PHP_VERSION}" php && rm php.tar.xz

WORKDIR /usr/src/php
COPY fix.patch /tmp/
RUN if [ "$FIX" = 1 ]; then patch -p1 < /tmp/fix.patch; fi \
    && ./configure --quiet --prefix=/opt/php --enable-zts --enable-embed=shared --disable-all --disable-cgi --enable-opcache \
        CFLAGS='-O2 -g' > /dev/null \
    && make -s -j"$(nproc)" > /dev/null \
    && make -s install > /dev/null

WORKDIR /repro
COPY repro.c run.sh php.ini ./
RUN gcc -O2 -g -pthread -o repro repro.c $(/opt/php/bin/php-config --includes) -L/opt/php/lib -lphp \
        -Wl,-rpath,/opt/php/lib \
    && chmod +x run.sh

# before 8.5 OPcache is a shared extension: loaded from php.ini
RUN if [ -n "$(find /opt/php/lib/php/extensions -name opcache.so 2> /dev/null)" ]; then \
        sed -i '1i zend_extension=opcache' php.ini; fi
ENV PHPRC=/repro/php.ini
ENTRYPOINT ["/repro/run.sh"]
