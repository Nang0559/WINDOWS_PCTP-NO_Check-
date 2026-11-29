using System.Collections.Generic;

namespace PCTP.Framework.UiLayout
{
    public interface IUiMenuStore
    {
        IList<UiMenuProfileInfo> ListProfiles(long actorUserId);
        IList<UiMenuRole> ListRoles(long actorUserId);
        UiMenuProfile Load(long actorUserId, string profileCode);
        void CreateProfile(long actorUserId, string actorCode, string profileCode, string displayName);
        /// <summary>Returns the new ConfigVersion. Throws <see cref="UiConfigConflictException"/> on a version mismatch.</summary>
        int Save(long actorUserId, string actorCode, UiMenuProfile profile, int expectedConfigVersion);
        /// <summary>Changes the priority of a profile. Returns the new ConfigVersion; throws <see cref="UiConfigConflictException"/> on a version mismatch.</summary>
        int SetOrder(long actorUserId, string actorCode, string profileCode, int expectedConfigVersion, int profileOrder);
        /// <summary>Deletes a profile with its nodes and role links (a copy stays in the audit trail). DEFAULT cannot be deleted.</summary>
        void DeleteProfile(long actorUserId, string actorCode, string profileCode, int expectedConfigVersion);
        /// <summary>Every active approved UI screen as a placeable item, whatever the actor may open (designer catalogue only).</summary>
        IList<UiMenuItemInfo> ListScreenItems(long actorUserId);
        /// <summary>Nodes of the profile that applies to the user (role profile, else DEFAULT). Empty = standard menu.</summary>
        IList<UiMenuNode> LoadRuntime(long actorUserId);
    }
}
