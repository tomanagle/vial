import sqlite3
c=sqlite3.connect(":memory:"); c.execute("create table t(a integer primary key,b text,c real)")
c.executemany("insert into t values(?,?,?)",((i,"n%d"%(i*7%1000),i*.5) for i in range(500000))); c.execute("create index i on t(b)")
print(c.execute("select b,sum(c),count(*) from t group by b order by 2 desc limit 3").fetchall())
