# syntax = docker/dockerfile:1

# Make sure RUBY_VERSION matches the Ruby version in .ruby-version and Gemfile
ARG RUBY_VERSION=3.2.6
FROM ruby:$RUBY_VERSION-alpine

# Rails app lives here
WORKDIR /rails

# Default to development environment for dev
# Deploy with RAILS_ENV=production and a SECRET_KEY_BASE
ENV RAILS_ENV="development" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT=""

# Install packages needed for development
RUN apk add --no-cache \
    build-base \
    git \
    pkgconfig \
    curl \
    sqlite-dev \
    sqlite \
    tzdata

# Install application gems
COPY Gemfile Gemfile.lock /rails/
RUN bundle install --gemfile=/rails/Gemfile

# Start the server by default, this can be overwritten at runtime
# A crash or a PC restart can leave tmp/pids/server.pid behind in the mounted folder.
# This stops Rails from starting the server (Error: "A server is already running").
# `exec` makes the server the main process, so `docker stop` reaches it directly.

EXPOSE 3000
CMD ["sh", "-c", "rm -f tmp/pids/server.pid && ./bin/rails db:prepare && exec ./bin/rails server -b 0.0.0.0"]
