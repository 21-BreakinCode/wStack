FROM python:3.9-slim@sha256:2d97f6910b16bd338d3060f261f53f144965f755599aab1acda1e13cf1731b1b
# The base image already has bash. This line stops the build if a later base image drops it.
RUN bash --version > /dev/null
# stack_swap.py sets YAML leaves with yq, so the comments and the layout of a rendered file stay
COPY --from=mikefarah/yq:4.30.8@sha256:cf6de587e3bf4e80e4395d82a6892e7897f5b5fb402e8243854d0bd7e0fa5bd1 /usr/bin/yq /usr/local/bin/yq
