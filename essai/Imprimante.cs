// Fausse imprimante a tickets au bout du cable (com0com) : imprimante.exe PORT bauds fichier secondes [papierApresOctets papierRevientMs]
// Repond au signal d'etat DLE EOT. Papier fini : baisse RTS (= CTS chez la caisse) et ne lit plus.
using System; using System.IO; using System.IO.Ports; using System.Threading;
public static class Imprimante { public static int Main(string[] a) {
  int baud=int.Parse(a[1]), fin=Environment.TickCount+int.Parse(a[3])*1000; long papier=a.Length>4?long.Parse(a[4]):0; int revient=a.Length>5?int.Parse(a[5]):0;
  SerialPort p=new SerialPort(a[0],baud,Parity.None,8,StopBits.One); p.ReadBufferSize=4096; p.DtrEnable=true; p.RtsEnable=true; p.Open(); long total=0; bool fini=false; int retour=0;
  using (FileStream f=new FileStream(a[2],FileMode.Create,FileAccess.Write,FileShare.Read)) { byte[] b=new byte[4096]; int x=0;
    while (Environment.TickCount<fin) {
      if (papier>0 && !fini && total>=papier) { if (retour==0) { p.RtsEnable=false; retour=Environment.TickCount+revient; Console.WriteLine("papier fini a " + total); } if (Environment.TickCount<retour) { Thread.Sleep(20); continue; } fini=true; p.RtsEnable=true; Console.WriteLine("papier remis"); }
      int n=p.BytesToRead; if (n==0) { Thread.Sleep(5); continue; } n=p.Read(b,0,Math.Min(n,b.Length)); f.Write(b,0,n); f.Flush(); total+=n;
      for (int i=0;i<n;i++) { if (x==0 && b[i]==0x10) x=1; else if (x==1 && b[i]==4) x=2; else if (x==2) { x=0; if (b[i]==1) p.Write(new byte[]{0x12},0,1); } else x=0; }
    } }
  p.Close(); Console.WriteLine("octets recus " + total); return 0; } }
