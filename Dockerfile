FROM php:8.4-fpm-bookworm

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git gosu nginx rsync supervisor unzip util-linux \
    libcurl4-openssl-dev libfreetype6-dev libicu-dev libjpeg62-turbo-dev \
    libonig-dev \
    libldap2-dev libpng-dev libpq-dev libsodium-dev libwebp-dev libxml2-dev libzip-dev \
    && docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp \
    && docker-php-ext-configure ldap --with-libdir="lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)" \
    && docker-php-ext-install -j"$(nproc)" \
       bcmath exif gd intl ldap mysqli opcache pcntl pdo_mysql pdo_pgsql pgsql soap sodium zip \
    && pecl install redis-6.2.0 && docker-php-ext-enable redis \
    && rm -rf /var/lib/apt/lists/* /tmp/pear

COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer
WORKDIR /opt/moodle
ARG MOODLE_TAG=v5.3.1
# A blank build argument from Coolify overrides the ARG default.
RUN git clone --depth 1 --branch "${MOODLE_TAG:-v5.3.1}" https://github.com/moodle/moodle.git . \
    && rm -rf .git
COPY plugins/ /tmp/moodle-plugins/
COPY docker/apply-plugin-policy.php /tmp/
RUN --mount=type=cache,id=moodle-composer,target=/var/cache/composer,sharing=locked \
    rm -f /tmp/moodle-plugins/.gitkeep \
    && cp -a /tmp/moodle-plugins/. public/ \
    && php /tmp/apply-plugin-policy.php public/lib/classes/plugin_manager.php \
    && php -l public/lib/classes/plugin_manager.php \
    && COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_CACHE_DIR=/var/cache/composer composer install --no-dev --classmap-authoritative --no-interaction \
    && rm -rf /tmp/moodle-plugins /tmp/apply-plugin-policy.php \
    && chown -R root:root /opt/moodle && chmod -R go-w /opt/moodle \
    && mkdir -p /opt/plugin-seed \
    && mv public/blocks public/local /opt/plugin-seed/ \
    && mkdir -p public/blocks public/local /run/php \
    && rm /etc/nginx/sites-enabled/default

COPY docker/install-state.php /usr/local/share/moodle/install-state.php
COPY docker/config.php /opt/moodle/config.php
COPY docker/moodle.ini /usr/local/etc/php/conf.d/99-moodle.ini
COPY docker/fpm.conf /usr/local/etc/php-fpm.d/zzz-moodle.conf
COPY docker/nginx.conf /etc/nginx/conf.d/moodle.conf
COPY docker/supervisord.conf /etc/supervisor/conf.d/moodle.conf
COPY --chmod=755 docker/entrypoint.sh docker/moodle-cli /usr/local/bin/
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["/usr/bin/supervisord", "-n", "-c", "/etc/supervisor/supervisord.conf"]
