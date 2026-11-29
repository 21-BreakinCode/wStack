FROM hashicorp/consul-template:0.43.1@sha256:59228ff7d5b1273fc1a6ddfcd07f85abf442be0445cdb2fc0f0331bace797135
COPY --from=alpine/helm:4.3.2@sha256:a3b9d617c0c30a6c488cebb429c4ba83995a26dc2184599af5fd408a361b2e67 /usr/bin/helm /usr/local/bin/helm
