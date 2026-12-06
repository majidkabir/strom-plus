FROM golang:1.24 AS build
WORKDIR /src
COPY . .
# go.sum is written here: this repo's CI and the image build reach the Go module proxy.
RUN go mod tidy && go vet ./... && go test ./... && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /strom-tesla .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /strom-tesla /strom-tesla
USER 65532:65532
EXPOSE 8095
ENTRYPOINT ["/strom-tesla"]
