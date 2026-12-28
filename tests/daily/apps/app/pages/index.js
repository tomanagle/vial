import { Client } from "pg";
import { createClient } from "redis";

export async function getServerSideProps() {
  const db = new Client("postgresql://postgres:local@postgres/postgres");
  const cache = createClient({ url: "redis://redis" });
  await db.connect();
  await cache.connect();
  try {
    const { rows } = await db.query("SELECT current_database() AS name");
    await cache.set("database", rows[0].name);
    return { props: { name: await cache.get("database") } };
  } finally {
    await db.end();
    await cache.quit();
  }
}
export default function Page({ name }) {
  return <main>{"before-" + name}</main>;
}
