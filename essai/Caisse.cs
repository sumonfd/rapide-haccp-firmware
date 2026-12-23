// Fausse caisse : garde le port ouvert toute la journee, comme un vrai logiciel de caisse, et imprime un ticket regulierement.
// caisse.exe PORT bauds mode secondes periodeMs delaiEcritureMs flux
//   mode : net (SerialPort .NET) | sync (appels simples, lecture 100 ms) | async | bloque (lecture sans fin sur la meme poignee)
//   flux : aucun | cts
using System; using System.IO; using System.IO.Ports; using System.Runtime.InteropServices; using System.Text; using System.Threading;
public static class Caisse {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr CreateFile(string n, uint a, uint s, IntPtr p, uint c, uint f, IntPtr t);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool WriteFile(IntPtr h, byte[] b, int n, out int w, IntPtr o);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool ReadFile(IntPtr h, byte[] b, int n, out int r, IntPtr o);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool BuildCommDCB(string d, byte[] dcb);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetCommState(IntPtr h, byte[] dcb);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool SetCommState(IntPtr h, byte[] dcb);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool SetCommTimeouts(IntPtr h, uint[] t);
  static StreamWriter log; static readonly object V=new object(); static int t0=Environment.TickCount;
  static void Dit(string s) { lock (V) { log.WriteLine((Environment.TickCount-t0).ToString().PadLeft(6) + " " + s); log.Flush(); } }
  public static byte[] Ticket(int n) {
    MemoryStream s = new MemoryStream(); Action<byte[]> a = delegate(byte[] x) { s.Write(x,0,x.Length); };
    a(new byte[]{0x1B,0x40,0x1B,0x61,1}); a(Encoding.ASCII.GetBytes("TICKET CAISSE " + n + "\n"));
    a(new byte[]{0x1B,0x61,0}); for (int i=0;i<12;i++) a(Encoding.ASCII.GetBytes("article " + n + "-" + i + "   2,50 EUR   ligne de ticket\n"));
    a(Encoding.ASCII.GetBytes("FIN TICKET " + n + "\n")); a(new byte[]{0x1B,0x70,0,25,250, 0x1B,0x64,4,0x1D,0x56,0x41,3}); return s.ToArray(); }
  public static int Main(string[] a) {
    string port=a[0]; int baud=int.Parse(a[1]); string mode=a[2]; int dur=int.Parse(a[3])*1000, per=int.Parse(a[4]); int delai=int.Parse(a[5]); bool cts=a[6]=="cts";
    log=new StreamWriter(a[7]); AppDomain.CurrentDomain.UnhandledException += delegate(object o, UnhandledExceptionEventArgs e) { Dit("PLANTAGE " + e.ExceptionObject.GetType().Name); };
    int n=0; int pire=0;
    if (mode=="rouvre" || mode=="quitte") {      // ferme son port au bout de periodeMs (rouvre : puis veut le rouvrir) ; l'imprimante attend du papier
      SerialPort q=new SerialPort(port,baud,Parity.None,8,StopBits.One); q.DtrEnable=true; if (cts) q.Handshake=Handshake.RequestToSend; q.Open(); Dit("ouvert"); Thread.Sleep(per); int c0=Environment.TickCount; q.Close(); int d0=Environment.TickCount; Dit("ferme en " + (d0-c0) + " ms");
      if (mode=="quitte") { while (Environment.TickCount-t0<dur) Thread.Sleep(100); Dit("caisse fermee normalement apres 0 tickets, attente la plus longue " + (d0-c0) + " ms"); return 0; }
      while (true) { try { q=new SerialPort(port,baud,Parity.None,8,StopBits.One); q.DtrEnable=true; if (cts) q.Handshake=Handshake.RequestToSend; else q.RtsEnable=true; q.Open(); break; } catch (Exception) { if (Environment.TickCount-d0>60000) { Dit("ERREUR port toujours occupe apres 60 s"); return 1; } Thread.Sleep(100); } }
      Dit("rouvert apres " + (Environment.TickCount-d0) + " ms"); while (Environment.TickCount-t0<dur) Thread.Sleep(100); q.Close(); Dit("caisse fermee normalement apres 0 tickets, attente la plus longue " + (d0-c0) + " ms"); return 0; }
    if (mode=="vraiferme" || mode=="vraireprend") {   // vrai port, rien au bout : un ticket, puis « break » = plus rien ne part (comme une imprimante sans papier)
      SerialPort q=new SerialPort(port,baud,Parity.None,8,StopBits.One); q.DtrEnable=true; q.RtsEnable=true; q.Open(); byte[] t1=Ticket(1); q.Write(t1,0,t1.Length); Thread.Sleep(300); long avant=Partis(q);
      q.BreakState=true; Dit("ouvert, ticket 1 parti (" + t1.Length + " octets), compteur " + avant + ", envoi suspendu");
      while (q.BytesToWrite<delai && Environment.TickCount-t0<30000) Thread.Sleep(5); Dit("notre etiquette est en file : " + q.BytesToWrite + " octets, partis " + (Partis(q)-avant));
      Thread.Sleep(per); Dit("apres " + per + " ms : " + q.BytesToWrite + " octets en file, partis " + (Partis(q)-avant));
      if (mode=="vraireprend") { q.BreakState=false; while (Environment.TickCount-t0<dur) Thread.Sleep(50); Dit("fin : " + q.BytesToWrite + " octets en file, partis " + (Partis(q)-avant)); q.Close(); return 0; }
      int c1=Environment.TickCount; q.Close(); int d1=Environment.TickCount; Dit("ferme en " + (d1-c1) + " ms");
      while (true) { try { q=new SerialPort(port,baud,Parity.None,8,StopBits.One); q.DtrEnable=true; q.RtsEnable=true; q.Open(); break; } catch (Exception) { if (Environment.TickCount-d1>60000) { Dit("ERREUR port toujours occupe apres 60 s"); return 1; } Thread.Sleep(100); } }
      Dit("rouvert apres " + (Environment.TickCount-d1) + " ms"); while (Environment.TickCount-t0<dur) Thread.Sleep(100); Dit("fin : partis depuis la reouverture " + Partis(q)); q.Close(); return 0; }
    if (mode=="questions") {      // interroge l'imprimante sans arret (DLE EOT 1, toutes les « delai » ms), et imprime un ticket toutes les « per » ms
      SerialPort q=new SerialPort(port,baud,Parity.None,8,StopBits.One); q.DtrEnable=true; q.RtsEnable=true; q.ReadTimeout=1000; q.Open(); Dit("ouvert questions"); int nq=0, sans=0, longue=0, prochain=per;
      while (Environment.TickCount-t0<dur) {
        if (Environment.TickCount-t0>=prochain) { n++; byte[] t=Ticket(n); int e0=Environment.TickCount; for (int i=0;i<t.Length;i+=64) q.Write(t,i,Math.Min(64,t.Length-i)); int e1=Environment.TickCount-e0; pire=Math.Max(pire,e1); Dit("ticket " + n + " en " + e1 + " ms"); prochain+=per; }
        int d0=Environment.TickCount; nq++; try { q.DiscardInBuffer(); q.Write(new byte[]{0x10,4,1},0,3); if (q.ReadByte()!=0x12) Dit("ERREUR reponse inattendue"); } catch (TimeoutException) { sans++; }
        int d=Environment.TickCount-d0; longue=Math.Max(longue,d); if (d>3000) Dit("question bloquee " + d + " ms"); Thread.Sleep(delai); }
      q.Close(); Dit("questions " + nq + ", sans reponse " + sans + ", la plus longue " + longue + " ms"); Dit("caisse fermee normalement apres " + n + " tickets, attente la plus longue " + pire + " ms"); return 0; }
    if (mode=="net") {
      SerialPort p=new SerialPort(port,baud,Parity.None,8,StopBits.One); p.DtrEnable=true; if (cts) p.Handshake=Handshake.RequestToSend; else p.RtsEnable=true; if (delai>0) p.WriteTimeout=delai;
      p.DataReceived += delegate { try { int k=p.BytesToRead; byte[] b=new byte[k]; int l=p.Read(b,0,k); Dit("recu " + l + " : " + BitConverter.ToString(b,0,Math.Min(l,8))); } catch (Exception x) { Dit("lecture " + x.GetType().Name); } };
      p.Open(); Dit("ouvert net");
      while (Environment.TickCount-t0<dur) { Thread.Sleep(per); n++; byte[] t=Ticket(n); int d0=Environment.TickCount; string e="";
        try { for (int i=0;i<t.Length;i+=64) p.Write(t,i,Math.Min(64,t.Length-i)); } catch (Exception x) { e=" ERREUR " + x.GetType().Name; }
        int d=Environment.TickCount-d0; pire=Math.Max(pire,d); Dit("ticket " + n + " en " + d + " ms" + e); }
      p.Close();
    } else {
      IntPtr h=CreateFile("\\\\.\\"+port,0xC0000000,0,IntPtr.Zero,3,mode=="async"?0x40000000u:0u,IntPtr.Zero); if (h==new IntPtr(-1)) { Dit("ouverture refusee " + Marshal.GetLastWin32Error()); return 1; }
      byte[] dcb=new byte[28]; dcb[0]=28; GetCommState(h,dcb); Buffer.BlockCopy(BitConverter.GetBytes(baud),0,dcb,4,4); Buffer.BlockCopy(BitConverter.GetBytes(cts?0x2015:0x1011),0,dcb,8,4); dcb[18]=8; dcb[19]=0; dcb[20]=0;
      if (!SetCommState(h,dcb)) Dit("ERREUR reglage refuse " + Marshal.GetLastWin32Error());
      SetCommTimeouts(h, mode=="bloque" ? new uint[]{0,0,0,0,(uint)delai} : new uint[]{50,0,100,0,(uint)delai});
      Dit("ouvert " + mode);
      if (mode=="bloque") { Thread f=new Thread(delegate() { byte[] r=new byte[64]; int lu; while (true) { ReadFile(h,r,1,out lu,IntPtr.Zero); Dit("recu " + lu); } }); f.IsBackground=true; f.Start(); }
      while (Environment.TickCount-t0<dur) { int f=Environment.TickCount+per; byte[] r=new byte[64]; int lu;
        while (Environment.TickCount<f && Environment.TickCount-t0<dur) { if (mode=="sync") { int l0=Environment.TickCount; ReadFile(h,r,64,out lu,IntPtr.Zero); if (lu>0) Dit("recu " + lu); int l1=Environment.TickCount-l0; if (l1>1000) Dit("question bloquee " + l1 + " ms"); } else Thread.Sleep(20); }
        if (Environment.TickCount-t0>=dur) break;
        if (mode=="bloque") continue;
        n++; byte[] t=Ticket(n); int w=0; int d0=Environment.TickCount;
        if (mode=="sync") { int fait=0; while (fait<t.Length) { byte[] m=new byte[Math.Min(64,t.Length-fait)]; Buffer.BlockCopy(t,fait,m,0,m.Length); if (!WriteFile(h,m,m.Length,out w,IntPtr.Zero) || w==0) break; fait+=w; } w=fait; } else w=EcrireAsync(h,t);
        int d=Environment.TickCount-d0; pire=Math.Max(pire,d); Dit("ticket " + n + " en " + d + " ms" + (w==t.Length?"":" ERREUR " + w + "/" + t.Length)); }
    }
    Dit("caisse fermee normalement apres " + n + " tickets, attente la plus longue " + pire + " ms"); return 0; }
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool WriteFile(IntPtr h, IntPtr b, int n, IntPtr w, IntPtr o);
  static long Partis(SerialPort q) { // compteur du pilote, lu sur la connexion de la caisse
    IntPtr h=SerialStreamAcces.Poignee(q); IntPtr r=Marshal.AllocHGlobal(32), o=Marshal.AllocHGlobal(64), e=CreateEvent(IntPtr.Zero,true,false,null);
    for (int i=0;i<64;i+=8) Marshal.WriteInt64(o,i,0); Marshal.WriteIntPtr(o,2*IntPtr.Size+8,new IntPtr(e.ToInt64()|1)); int lu; bool ok=DeviceIoControl(h,0x001B008C,IntPtr.Zero,0,r,24,out lu,o); if (!ok) ok=GetOverlappedResult(h,o,out lu,true); return ok?(long)(uint)Marshal.ReadInt32(r,4):-1L; }
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool DeviceIoControl(IntPtr h, uint c, IntPtr e, int le, IntPtr r, int lr, out int lu, IntPtr o);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetOverlappedResult(IntPtr h, IntPtr o, out int n, bool w);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] static extern IntPtr CreateEvent(IntPtr s, bool m, bool i, string n);
  static int EcrireAsync(IntPtr h, byte[] t) { IntPtr b=Marshal.AllocHGlobal(t.Length), o=Marshal.AllocHGlobal(64); Marshal.Copy(t,0,b,t.Length); for (int i=0;i<64;i+=8) Marshal.WriteInt64(o,i,0); IntPtr e=CreateEvent(IntPtr.Zero,true,false,null); Marshal.WriteIntPtr(o,2*IntPtr.Size+8,e); WriteFile(h,b,t.Length,IntPtr.Zero,o); int n; return GetOverlappedResult(h,o,out n,true)?n:-1; }
}
public static class SerialStreamAcces { public static IntPtr Poignee(SerialPort q) { // la poignee Windows de SerialPort (champ prive _handle)
  Microsoft.Win32.SafeHandles.SafeFileHandle x=(Microsoft.Win32.SafeHandles.SafeFileHandle)q.BaseStream.GetType().GetField("_handle",System.Reflection.BindingFlags.NonPublic|System.Reflection.BindingFlags.Instance).GetValue(q.BaseStream); return x.DangerousGetHandle(); } }
