import org.testcontainers.containers.GenericContainer;

class Check {
    public static void main(String[] args) throws Exception {
        try (var c = new GenericContainer<>("alpine:3.22").withCommand("sleep", "60")) {
            c.start();
            var result = c.execInContainer("echo", "java");
            if (result.getExitCode() != 0 || !result.getStdout().equals("java\n")) {
                throw new AssertionError(result);
            }
        }
    }
}
