FROM python:3.9-slim@sha256:2d97f6910b16bd338d3060f261f53f144965f755599aab1acda1e13cf1731b1b
# The base image already has bash. This line stops the build if a later base image drops it.
RUN bash --version > /dev/null
