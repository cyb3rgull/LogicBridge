"""our own small server for downloads that go wrong (127.0.0.1 only); server.py <port> <seconds>. Body: every byte = (offset*7+offset>>8)&255 of 6 MB"""
import sys,time,threading,http.server,socketserver
N=6*1024*1024; body=bytes(((i*7)+(i>>8))&255 for i in range(65536*4))*(N//(65536*4)); seen={}; t0=time.time()
class H(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*a): pass
    def do_HEAD(self): self.do_GET()
    def do_GET(self):
        k=self.path.split('/')[1]; full=self.path; seen[full]=seen.get(full,0)+1; first=seen[full]==1; r=self.headers.get('Range')
        if k=='ui':
            import os; k=open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'mode.txt')).read().strip(); first=True
        print('%.1f'%(time.time()-t0),self.command,full,r,self.headers.get('If-Range'),flush=True)
        if k=='dead': time.sleep(120); return
        ranges=k not in('norange','short'); start=0
        self.send_response(206 if r and ranges else 200)
        if r and ranges:
            start=int(r.split('=')[1].split('-')[0]); self.send_header('Content-Range','bytes %d-%d/%d'%(start,N-1,N))
        self.send_header('Content-Length',str(N-start)); self.send_header('Content-Type','application/zip')
        if ranges: self.send_header('Accept-Ranges','bytes'); self.send_header('ETag','"lb1"')
        self.end_headers()
        if self.command=='HEAD': return
        end=N
        if k in('stall','drop','norange','short') and first: end=start+2*1024*1024+123
        if k=='stall3': end=min(N,start+1024*1024+5)
        try:
            o=start
            while o<end:
                n=min(65536,end-o); self.wfile.write(body[o:o+n]); o+=n
                if k in('slow','stall3'): time.sleep(0.05)
            if end<N:
                self.wfile.flush()
                if k in('stall','norange','stall3'): time.sleep(40)
                self.close_connection=True; self.connection.close()
        except Exception as e: print('  ended',type(e).__name__,flush=True); self.close_connection=True
class S(socketserver.ThreadingMixIn,http.server.HTTPServer): daemon_threads=True
s=S(('127.0.0.1',int(sys.argv[1])),H); threading.Timer(float(sys.argv[2]),s.shutdown).start(); print('ready',flush=True); s.serve_forever()
