FROM golang:1.27.5-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN --mount=type=secret,id=build_ca,target=/etc/ssl/certs/ca-certificates.crt go mod download
COPY cmd cmd
COPY internal internal
COPY sdk sdk
COPY addons addons
RUN mkdir /sessions && CGO_ENABLED=0 go build -trimpath -o /homelab ./cmd/homelab

FROM scratch
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY --from=build /homelab /homelab
COPY --from=build --chown=65532:65532 /sessions /sessions
USER 65532:65532
EXPOSE 8080 9090
ENTRYPOINT ["/homelab"]
