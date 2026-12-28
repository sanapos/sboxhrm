using System.Reflection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.DTOs.Tasks;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests;

/// <summary>Giao việc cho nhiều người: ai cũng được báo, và chỉ báo khi có gì liên quan tới họ.</summary>
public class TaskNotifyTests
{
    public class Inbox : DispatchProxy
    {
        public readonly List<(List<Guid> To, string Title, string Message)> Sent = [];
        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            if (m?.Name == nameof(ISystemNotificationService.CreateAndSendToUsersAsync))
                Sent.Add((((IEnumerable<Guid>)args![0]!).Order().ToList(), (string)args[2]!, (string)args[3]!));
            else if (m?.Name == nameof(ISystemNotificationService.CreateAndSendAsync))
                Sent.Add(([(Guid)args![0]!], (string)args[2]!, (string)args[3]!));
            return Task.CompletedTask;
        }
    }

    readonly NotifyTestStore _s = new();
    readonly Guid _owner;
    readonly NotifyTestStore.Staff _main, _co, _other;
    readonly Inbox _inbox;
    readonly ISystemNotificationService _service;
    static readonly DateTime Due = new(2027, 1, 5, 17, 0, 0);

    public TaskNotifyTests()
    {
        _owner = _s.Account(Roles.Admin);
        _main = _s.Person(Roles.Employee);
        _co = _s.Person(Roles.Employee);
        _other = _s.Person(Roles.Employee);
        _service = DispatchProxy.Create<ISystemNotificationService, Inbox>();
        _inbox = (Inbox)(object)_service;
    }

    TasksController Api(Guid? user = null, Roles role = Roles.Admin) => _s.As(new TasksController(_s.Db, _service), user ?? _owner, role);

    WorkTask NewTask(params Guid[] people)
    {
        var task = new WorkTask
        {
            Id = Guid.NewGuid(), StoreId = _s.Id, TaskCode = $"CV{Guid.NewGuid():N}"[..8], Title = "Lau kho", AssignedById = _owner,
            AssigneeId = people[0], Status = WorkTaskStatus.Assigned, DueDate = Due, IsActive = true,
        };
        _s.Db.WorkTasks.Add(task);
        foreach (var p in people)
            _s.Db.TaskAssignees.Add(new TaskAssignee { Id = Guid.NewGuid(), TaskId = task.Id, EmployeeId = p });
        _s.Db.SaveChanges();
        _s.Db.ChangeTracker.Clear();
        return task;
    }

    (List<Guid> To, string Title, string Message) Only()
    {
        var sent = Assert.Single(_inbox.Sent);
        _inbox.Sent.Clear();
        _s.Db.ChangeTracker.Clear();
        return sent;
    }

    static List<Guid> Ids(params Guid[] ids) => ids.Order().ToList();

    [Fact]
    public async Task Sua_viec_chi_bao_nguoi_moi_duoc_giao_va_khi_doi_han()
    {
        var task = NewTask(_main.Employee);

        // Trước đây sửa tên cũng gửi lại «Việc mới» cho người đang làm.
        await Api().UpdateTaskFull(task.Id, new UpdateTaskDto { Title = "Lau kho lạnh", AssigneeId = _main.Employee, AssigneeIds = [_main.Employee], DueDate = Due });
        Assert.Empty(_inbox.Sent);
        _s.Db.ChangeTracker.Clear();

        await Api().UpdateTaskFull(task.Id, new UpdateTaskDto { AssigneeId = _main.Employee, AssigneeIds = [_main.Employee, _co.Employee], DueDate = Due });
        var added = Only();
        Assert.Equal([_co.User], added.To);
        Assert.Equal("Việc mới: Lau kho lạnh", added.Title);
        Assert.Equal("Bạn được giao việc · hạn 17:00 05/01", added.Message);

        await Api().UpdateTaskFull(task.Id, new UpdateTaskDto { DueDate = Due.AddDays(1) });
        var due = Only();
        Assert.Equal(Ids(_main.User, _co.User), due.To);
        Assert.Equal("Đổi hạn: Lau kho lạnh", due.Title);
        Assert.Equal("Hạn mới 17:00 06/01 · trước là 17:00 05/01", due.Message);
    }

    [Fact]
    public async Task Huy_va_giao_hang_loat_bao_ca_nguoi_lam_cung()
    {
        var a = NewTask(_main.Employee, _co.Employee);
        await Api().DeleteTask(a.Id);
        var gone = Only();
        Assert.Equal(Ids(_main.User, _co.User), gone.To);
        Assert.Equal("Đã hủy việc: Lau kho", gone.Title);

        var b = NewTask(_main.Employee, _co.Employee);
        await Api().BatchDelete(new BatchDeleteDto { TaskIds = [b.Id] });
        Assert.Equal(Ids(_main.User, _co.User), Only().To);

        var c = NewTask(_main.Employee);
        await Api().BatchAssign(new BatchAssignDto { TaskIds = [c.Id], AssigneeId = _co.Employee, AssigneeIds = [_co.Employee, _other.Employee] });
        Assert.Equal(Ids(_co.User, _other.User), Only().To);
    }

    [Fact]
    public async Task Doi_trang_thai_bao_dung_phia_con_lai()
    {
        var task = NewTask(_main.Employee, _co.Employee);

        await Api().UpdateTaskStatus(task.Id, new UpdateTaskStatusDto { Status = WorkTaskStatus.OnHold });
        var held = Only();
        Assert.Equal(Ids(_main.User, _co.User), held.To); // người giao đổi → mọi người đang làm
        Assert.Equal("Lau kho: tạm hoãn", held.Title);

        await Api(_main.User, Roles.Employee).UpdateTaskStatus(task.Id, new UpdateTaskStatusDto { Status = WorkTaskStatus.InProgress });
        Assert.Equal([_owner], Only().To); // người làm đổi → người giao

        await Api(_main.User, Roles.Employee).UpdateTaskStatus(task.Id, new UpdateTaskStatusDto { Status = WorkTaskStatus.Completed });
        var done = Only(); // chỉ một thông báo «Hoàn thành», không kèm «trạng thái thay đổi»
        Assert.Equal([_owner], done.To);
        Assert.Equal("Hoàn thành: Lau kho", done.Title);
    }

    [Fact]
    public async Task Khong_gui_nham_sang_tai_khoan_trung_ma_o_cua_hang_khac()
    {
        var noAccount = _s.Profile(user: null);
        var code = _s.Db.Employees.Single(e => e.Id == noAccount).EmployeeCode;
        var stranger = _s.Account(Roles.Employee, store: Guid.NewGuid());
        _s.Db.ChangeTracker.Clear();
        var user = _s.Db.Users.Single(u => u.Id == stranger);
        user.UserName = code;
        user.NormalizedUserName = code.ToUpperInvariant();
        _s.Db.Users.Update(user);
        await _s.Db.SaveChangesAsync();
        _s.Db.ChangeTracker.Clear();

        await Api().DeleteTask(NewTask(noAccount).Id);
        Assert.Empty(_inbox.Sent);
    }
}
