using System;

namespace PCTP.Shared.Common
{
    // Test-only transaction port; production IUnitOfWork remains untouched.
    public interface IUnitOfWork
    {
        bool IsInTransaction { get; }
        void Begin();
        void Commit();
        void Rollback();
    }
}
