package main

import (
    "context"
    "io"
    "log"

    tc "github.com/testcontainers/testcontainers-go"
)

func main() {
    ctx := context.Background()
    c, err := tc.Run(ctx, "alpine:3.22", tc.WithCmd("sleep", "60"))
    if err != nil { log.Fatal(err) }
    defer tc.TerminateContainer(c)
    code, reader, err := c.Exec(ctx, []string{"echo", "go"})
    if err != nil || code != 0 { panic("exec failed") }
    body, err := io.ReadAll(reader)
    if err != nil || len(body) == 0 { panic("missing output") }
}
