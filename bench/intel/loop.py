s=0; d={}
for i in range(3000000):
    s=(s*31+i)&0xffffffff; d[s&1023]=i
print(s,len(d))
