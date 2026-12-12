'use strict';
'require view';
'require ui';
'require rpc';

var callStatus  = rpc.declare({ object: 'luci.fwbuilder-extroot', method: 'status' });
var callDevices = rpc.declare({ object: 'luci.fwbuilder-extroot', method: 'devices' });
var callApply   = rpc.declare({ object: 'luci.fwbuilder-extroot', method: 'apply', params: [ 'device' ] });
var callDisable = rpc.declare({ object: 'luci.fwbuilder-extroot', method: 'disable' });

function notify(msg, kind) {
	ui.addNotification(null, E('p', {}, msg), kind || 'info');
}

/* LuCI 表单标准的两列行：左标题 + 右内容。
   用 .cbi-value 而非 .tr/.td —— 后者需要 table 容器与配套类名，
   结构不匹配时标签与值会上下堆叠（0.9.0 首版即如此）。 */
function row(label, value) {
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title' }, label),
		E('div', { 'class': 'cbi-value-field' }, value)
	]);
}

/* 设备表格：表头（devHeader）单独一行给出列名，
   数据行（cell）只放取值，避免「设备/文件系统/容量/操作」出现两遍。
   两者共用 DEV_COLS 列宽，保证上下对齐。 */
var DEV_COLS = [
	{ key: 'device', title: '设备', width: '26%' },
	{ key: 'fstype', title: '文件系统', width: '20%' },
	{ key: 'size',   title: '容量',     width: '26%' },
	{ key: 'action', title: '操作',     width: '28%' }
];

function cell(value, width) {
	return E('div', {
		'style': 'flex:0 0 ' + width + ';width:' + width +
			';min-width:0;padding-right:12px;word-break:break-all'
	}, value);
}

function devHeader() {
	return E('div', {
		'style': 'display:flex;align-items:flex-start;padding:8px 0 6px;' +
			'border-bottom:1px solid #e8e8e8;margin-bottom:2px'
	}, DEV_COLS.map(function (c) {
		return E('div', {
			'style': 'flex:0 0 ' + c.width + ';width:' + c.width +
				';min-width:0;padding-right:12px;font-size:12px;font-weight:600;color:#666'
		}, c.title);
	}));
}

function section(title, nodes) {
	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, title),
		E('div', { 'class': 'cbi-section-node' }, nodes)
	]);
}

return view.extend({
	load: function () {
		return Promise.all([
			L.resolveDefault(callStatus(), {}),
			L.resolveDefault(callDevices(), { devices: [] })
		]);
	},

	render: function (data) {
		var st = data[0] || {};
		var devs = (data[1] && data[1].devices) || [];

		/* ---------- 当前状态 ---------- */
		var statusRows = [
			row('当前 /overlay 设备', st.device || '—'),
			row('文件系统', st.fstype || '—'),
			row('容量', '总计 ' + (st.size_h || '—') + '　　已用 ' + (st.used_h || '—') +
				' / 可用 ' + (st.avail_h || '—')),
			row('当前状态',
				st.is_extroot
					? E('strong', { 'style': 'color:#16a34a' }, '已是 extroot（外部存储）')
					: E('span', {}, '使用 Flash 内置 overlay'))
		];

		if (st.is_extroot) {
			statusRows.push(row('', E('button', {
				'class': 'cbi-button cbi-button-remove',
				'click': function () {
					var b = this;
					b.disabled = true;
					callDisable().then(function (res) {
						notify((res && res.message) || '已关闭 extroot', 'info');
						setTimeout(function () { location.reload(); }, 2000);
					}).catch(function (e) {
						notify('调用失败：' + e.message, 'error');
						b.disabled = false;
					});
				}
			}, '关闭 extroot')));
		}

		/* ---------- 警告 ---------- */
		var warnBox = E('div', {
			'class': 'cbi-section',
			'style': 'border-left:4px solid #dc2626;background:rgba(220,38,38,.07);padding:14px 18px'
		}, [
			E('p', { 'style': 'margin:0 0 8px;font-weight:600;color:#dc2626' },
				'配置 extroot 会格式化目标设备'),
			E('ul', { 'style': 'margin:0;padding-left:20px;line-height:1.8' }, [
				E('li', {}, '目标设备会被格式化为 ext4，该设备上的全部数据将丢失且不可恢复'),
				E('li', {}, '现有 overlay 的配置与已装软件包会被复制到该设备'),
				E('li', {}, '配置完成后需重启才生效；重启前请勿拔出该设备'),
				E('li', {}, '任何一步失败都会自动回滚 fstab，不会留下半成品配置')
			])
		]);

		/* ---------- USB 设备 ---------- */
		var devRows = devs.map(function (d) {
			var isCurrent = (d.device === st.device);

			var action = isCurrent
				? E('strong', { 'style': 'color:#16a34a' }, '当前 overlay 设备')
				: E('button', {
					'class': 'cbi-button cbi-button-apply important',
					'click': function () {
						var b = this;
						b.disabled = true;
						b.textContent = '处理中…';
						callApply(d.device).then(function (res) {
							if (res && res.ok) {
								notify(res.message + '（设备 ' + res.device + '，UUID ' + res.uuid + '）', 'info');
							} else {
								notify('配置失败：' + ((res && res.error) || '未知错误') +
									'　日志：' + ((res && res.log) || '/tmp/fwb-extroot.log'), 'error');
							}
							setTimeout(function () { location.reload(); }, 3000);
						}).catch(function (e) {
							notify('调用失败：' + e.message, 'error');
							b.disabled = false;
							b.textContent = '配置为 extroot';
						});
					}
				}, '配置为 extroot');

			return E('div', {
				'style': 'display:flex;align-items:flex-start;padding:10px 0;' +
					'border-bottom:1px solid #f0f0f0'
			}, [
				cell(d.device, DEV_COLS[0].width),
				cell(d.fstype || '未知', DEV_COLS[1].width),
				cell(d.size_h || '—', DEV_COLS[2].width),
				cell(action, DEV_COLS[3].width)
			]);
		});

		if (!devRows.length) {
			devRows = [ E('p', { 'style': 'margin:12px 0' },
				'未检测到 USB 存储设备（只列出确认挂在 USB 总线上的设备）') ];
		} else {
			devRows.unshift(devHeader());
		}

		/* ---------- 说明 ---------- */
		var help = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, 'extroot 是什么'),
			E('div', { 'class': 'cbi-section-node' }, [
				E('p', { 'style': 'margin:12px 0 10px' },
					'OpenWrt 的系统分两层：/rom 是只读的固件本体，/overlay 是可写层——' +
					'装的软件包、改的配置都写在 overlay 里。'),
				E('p', { 'style': 'margin:0 0 10px' },
					'刷机后 overlay 在 Flash 上，部分设备 Flash 容量很小。' +
					'extroot 就是把这个可写层挪到 U 盘上，容量变成 U 盘大小。'),
				E('p', { 'style': 'margin:0 0 10px' },
					'做完后 Flash 不再被频繁写入，U 盘承担全部读写。拔掉 U 盘重启，' +
					'系统会退回 Flash 的 overlay（不会变砖，但 U 盘上装的软件包会不可见）。'),
				E('p', { 'style': 'margin:0 0 12px' },
					'若日后想取消，点上方「关闭 extroot」再重启即可。')
			])
		]);

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', { 'name': 'content' }, 'Extroot 扩容'),
			E('div', { 'class': 'cbi-map-descr' },
				'把 /overlay 可写层从 Flash 挪到 USB 存储，解决 overlay 空间不足。'),
			section('当前 overlay 状态', statusRows),
			warnBox,
			section('USB 存储设备', devRows),
			help
		]);
	}
});
