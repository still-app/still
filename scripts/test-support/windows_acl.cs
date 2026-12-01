using System;
using System.ComponentModel;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Security.Principal;

public static class WindowsAclAudit {
  [StructLayout(LayoutKind.Sequential)] struct Luid { public uint Low; public int High; }
  [StructLayout(LayoutKind.Sequential)] struct SidAttrs { public IntPtr Sid; public uint Attributes; }
  [StructLayout(LayoutKind.Sequential)] struct Request {
    public uint DesiredAccess; public IntPtr PrincipalSelfSid, ObjectTypeList;
    public uint ObjectTypeListLength; public IntPtr OptionalArguments;
  }
  [StructLayout(LayoutKind.Sequential)] struct Reply {
    public uint ResultListLength; public IntPtr GrantedAccessMask, SaclEvaluationResults, Error;
  }
  [DllImport("authz.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  static extern bool AuthzInitializeResourceManager(uint flags, IntPtr access, IntPtr groups, IntPtr free, string name, out IntPtr handle);
  [DllImport("authz.dll", SetLastError=true)] static extern bool AuthzInitializeContextFromSid(uint flags, IntPtr sid, IntPtr manager, IntPtr expiry, Luid id, IntPtr args, out IntPtr context);
  [DllImport("authz.dll", SetLastError=true)] static extern bool AuthzAddSidsToContext(IntPtr context, [In] SidAttrs[] sids, uint count, IntPtr restricted, uint restrictedCount, out IntPtr added);
  [DllImport("authz.dll", SetLastError=true)] static extern bool AuthzAccessCheck(uint flags, IntPtr context, ref Request request, IntPtr audit, byte[] sd, IntPtr optional, uint count, ref Reply reply, IntPtr cached);
  [DllImport("authz.dll")] static extern bool AuthzFreeContext(IntPtr context);
  [DllImport("authz.dll")] static extern bool AuthzFreeResourceManager(IntPtr manager);

  static void Check(bool ok) { if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error()); }
  static IntPtr Sid(string value, List<IntPtr> allocated) {
    var sid = new SecurityIdentifier(value); var bytes = new byte[sid.BinaryLength]; sid.GetBinaryForm(bytes,0);
    var memory=Marshal.AllocHGlobal(bytes.Length); Marshal.Copy(bytes,0,memory,bytes.Length); allocated.Add(memory); return memory;
  }

  // Synthetic unrelated user + ordinary enabled groups, no administrator SID
  // and no created account/logon/credentials. FILE_READ_DATA uses a concrete
  // access bit, avoiding GENERIC_READ mapping ambiguities.
  public static string ReadCheck(byte[] descriptor) {
    var allocated=new List<IntPtr>(); IntPtr manager=IntPtr.Zero, initial=IntPtr.Zero, context=IntPtr.Zero;
    try {
      Check(AuthzInitializeResourceManager(1,IntPtr.Zero,IntPtr.Zero,IntPtr.Zero,"Still isolated ACL audit",out manager));
      Check(AuthzInitializeContextFromSid(2,Sid("S-1-5-21-222222221-333333331-444444441-1009",allocated),manager,IntPtr.Zero,new Luid(),IntPtr.Zero,out initial));
      var groups=new SidAttrs[] {
        new SidAttrs { Sid=Sid("S-1-1-0",allocated), Attributes=7 },
        new SidAttrs { Sid=Sid("S-1-5-11",allocated), Attributes=7 },
        new SidAttrs { Sid=Sid("S-1-5-32-545",allocated), Attributes=7 }
      };
      Check(AuthzAddSidsToContext(initial,groups,(uint)groups.Length,IntPtr.Zero,0,out context));
      var granted=Marshal.AllocHGlobal(4); allocated.Add(granted); Marshal.WriteInt32(granted,0);
      var error=Marshal.AllocHGlobal(4); allocated.Add(error); Marshal.WriteInt32(error,0);
      var request=new Request { DesiredAccess=1 };
      var reply=new Reply { ResultListLength=1,GrantedAccessMask=granted,Error=error,SaclEvaluationResults=IntPtr.Zero };
      Check(AuthzAccessCheck(0,context,ref request,IntPtr.Zero,descriptor,IntPtr.Zero,0,ref reply,IntPtr.Zero));
      return "granted="+Marshal.ReadInt32(granted)+";error="+Marshal.ReadInt32(error);
    } finally {
      if(context!=IntPtr.Zero)AuthzFreeContext(context);
      if(initial!=IntPtr.Zero)AuthzFreeContext(initial);
      if(manager!=IntPtr.Zero)AuthzFreeResourceManager(manager);
      foreach(var memory in allocated)Marshal.FreeHGlobal(memory);
    }
  }

}


