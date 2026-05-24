FROM ubuntu:22.04 as base
USER root

# Prevent apt from prompting for timezone etc
ENV DEBIAN_FRONTEND=noninteractive

## Setting default environment variables
ENV WEB_ROOT=/web_root
ENV ARCHES_ROOT=${WEB_ROOT}/arches
ENV WHEELS=/wheels
ENV PYTHONUNBUFFERED=1

RUN DEBIAN_FRONTEND=noninteractive apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y make software-properties-common tzdata \
    && ln -fs /usr/share/zoneinfo/America/New_York /etc/localtime \
    && dpkg-reconfigure --frontend noninteractive tzdata \
    && add-apt-repository ppa:deadsnakes/ppa \
    && apt-get update


FROM base as wheelbuilder
WORKDIR ${WHEELS}

RUN set -ex \
    && BUILD_DEPS=" \
        build-essential \
        python3.12 \
        python3.12-dev \
        libffi-dev \
        pkg-config \
        libssl-dev \
        libxml2-dev \
        libproj-dev \
        libjson-c-dev \
        xsltproc \
        docbook-xsl \
        curl \
        libldap2-dev libsasl2-dev ldap-utils \
        dos2unix \
        " \
    && apt-get update -y \
    && apt-get install -y --no-install-recommends $BUILD_DEPS \
    && curl -fsSL https://bootstrap.pypa.io/get-pip.py | python3.12

RUN python3.12 -m pip wheel --no-cache-dir gunicorn \
    && python3.12 -m pip wheel --no-cache-dir django-auth-ldap

# Add Docker-related files
COPY docker/entrypoint.sh ${WHEELS}/entrypoint.sh
RUN chmod -R 700 ${WHEELS} && dos2unix ${WHEELS}/*.sh


FROM base
RUN mkdir ${WEB_ROOT}
COPY --from=wheelbuilder ${WHEELS} /wheels
RUN apt-get update -y && apt-get install -y --no-install-recommends curl gnupg

RUN set -ex \
    && RUN_DEPS=" \
        mime-support \
        libgdal-dev \
        python3.12 \
        python3.12-venv \
        postgresql-client \
        curl \
        gnupg \
        dos2unix \
        git \
        build-essential \
        python3.12 \
        python3.12-dev \
        libffi-dev \
        pkg-config \
        libssl-dev \
    " \
    && curl -fsSL https://deb.nodesource.com/gpgkey/nodesource.gpg.key | gpg --dearmor -o /usr/share/keyrings/nodesource.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/nodesource.gpg] https://deb.nodesource.com/node_20.x nodistro main" > /etc/apt/sources.list.d/nodesource.list \
    && curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor -o /usr/share/keyrings/postgresql.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/postgresql.gpg] http://apt.postgresql.org/pub/repos/apt jammy-pgdg main" > /etc/apt/sources.list.d/pgdg.list \
    && apt-get update -y \
    && apt-get install -y --no-install-recommends $RUN_DEPS \
    && apt-get install -y nodejs

# Install npm components
COPY ./package.json ${ARCHES_ROOT}/package.json
COPY ./package-lock.json ${ARCHES_ROOT}/package-lock.json
WORKDIR ${ARCHES_ROOT}
RUN npm ci 


## Install virtualenv
WORKDIR ${WEB_ROOT}
RUN mv ${WHEELS}/entrypoint.sh entrypoint.sh
RUN python3.12 -m venv ENV \
    && . ENV/bin/activate \
    && pip install requests \
    && pip install redis \
    && pip install -f ${WHEELS} django-auth-ldap \
    && pip install -f ${WHEELS} gunicorn \
    && rm -rf ${WHEELS} \
    && rm -rf /root/.cache/pip/*

# Install the Arches application
COPY . ${ARCHES_ROOT}
WORKDIR ${ARCHES_ROOT}
RUN . ../ENV/bin/activate \
    && pip install -e ".[dev]"

WORKDIR ${ARCHES_ROOT}
COPY docker/gunicorn_config.py ${ARCHES_ROOT}/gunicorn_config.py
COPY docker/settings_local.py ${ARCHES_ROOT}/arches/settings_local.py

ENTRYPOINT ["../entrypoint.sh"]
CMD ["run_arches"]
EXPOSE 8000
