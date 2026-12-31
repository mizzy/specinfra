require 'spec_helper'

describe Specinfra::Backend::Ssh do
  # Replays the chunks received from a remote host. A chunk following :password
  # is delivered only after the password is sent.
  class FakeSshChannel
    attr_reader :sent

    def initialize(chunks)
      @chunks = chunks
      @sent = []
    end

    def request_pty
      yield self, true
    end

    def exec(command)
      yield self, true
    end

    def on_data(&block)
      @on_data = block
    end

    def on_extended_data; end
    def on_request(type); end

    def send_data(data)
      @sent << data
    end

    def replay
      expected = 0
      @chunks.each do |chunk|
        if chunk == :password
          expected += 1
          raise "sudo prompt was not detected" if @sent.size < expected
        else
          @on_data.call(self, chunk)
        end
      end
    end
  end

  let(:channel) { FakeSshChannel.new(chunks) }
  let(:ssh) do
    ssh = double(:ssh)
    allow(ssh).to receive(:open_channel) { |&block| block.call(channel) }
    allow(ssh).to receive(:loop) { channel.replay }
    ssh
  end
  let(:handled) { [] }
  let(:backend) do
    backend = Specinfra::Backend::Ssh.new(
      :ssh => ssh,
      :host => 'example.com',
      :ssh_options => { :user => 'foo' },
      :sudo_password => 'secret',
      :request_pty => true
    )
    backend.stdout_handler = lambda { |data| handled << data }
    backend
  end

  subject(:stdout) { backend.send(:ssh_exec!, 'sudo ...')[:stdout] }

  shared_examples 'sends the password and returns only the command output' do
    it do
      expect(stdout).to eq "\r\nhello\r\n"
      expect(channel.sent).to eq ["secret\n"]
      expect(handled.join).to eq "\r\nhello\r\n"
    end
  end

  shared_examples 'aborts because of the wrong password' do
    it do
      expect(backend).to receive(:abort).with(/\AWrong sudo password!.*example\.com/).and_raise(SystemExit)
      expect { stdout }.to raise_error(SystemExit)
      expect(channel.sent).to eq ["secret\n"]
    end
  end

  describe '#ssh_exec!' do
    context 'with sudo.ws' do
      let(:chunks) { ["Password: ", :password, "\r\n", "hello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    context 'with sudo.ws and pwfeedback' do
      let(:chunks) { ["Password: ", :password, "******", "\b \b\b \b\b \b\b \b\b \b\b \b\r\n", "hello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    context 'with sudo.ws and wrong password' do
      let(:chunks) { ["Password: ", :password, "\r\n", "Sorry, try again.\r\n", "Password: "] }
      include_examples 'aborts because of the wrong password'
    end

    context 'with sudo-rs' do
      let(:chunks) { ["[sudo: Password: ] Password: ", :password, "****", "**\b \b\b \b\b", " \b\b \b\b \b\b \b", "\r\n", "hello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    context 'with sudo-rs 0.2.14 or later' do
      let(:chunks) { ["[sudo: Password: ] Password: ", :password, "******", "\b \b\b \b\b \b\b \b\b \b\b \b\e[0K", "\r\n", "hello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    context 'with sudo-rs and output in the same chunk as the feedback' do
      let(:chunks) { ["[sudo: Password: ] Password: ", :password, "*\b \b\r\nhello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    context 'with sudo-rs and feedback turned off by TAB' do
      let(:chunks) { ["[sudo: Password: ] Password: ", :password, "**(no echo)\r\n", "hello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    context 'with sudo-rs without pwfeedback' do
      let(:chunks) { ["[sudo: Password: ] Password: ", :password, "\r\n", "hello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    context 'with sudo-rs and Kerberos' do
      let(:chunks) { ["[sudo: Password: ] Password for foo@EXAMPLE.COM: ", :password, "*\b \b\r\n", "hello\r\n"] }
      include_examples 'sends the password and returns only the command output'
    end

    ['Current password: ', 'New password: ', 'Retype new password: ', 'Verification code: '].each do |message|
      context "with sudo-rs asking for other than the password (#{message.strip})" do
        let(:chunks) { ["[sudo: Password: ] Password: ", :password, "*\b \b\r\n", "[sudo: Password: ] #{message}"] }

        it 'should not send the password' do
          stdout
          expect(channel.sent).to eq ["secret\n"]
        end
      end
    end

    ['sudo', 'sudo-rs'].each do |prefix|
      context "with sudo-rs and wrong password (prefix: #{prefix})" do
        let(:chunks) { ["[sudo: Password: ] Password: ", :password, "*\b \b", "\r\n#{prefix}: Authentication failed, try again.\r\n", "[sudo: Password: ] Password: "] }
        include_examples 'aborts because of the wrong password'
      end
    end

    context 'when the password is not required' do
      let(:chunks) { ["*** \b\r\n", "hello\r\n"] }

      it 'should keep the output as is' do
        expect(stdout).to eq "*** \b\r\nhello\r\n"
        expect(channel.sent).to be_empty
      end
    end

    context 'when the command output starts with asterisks' do
      let(:chunks) { ["[sudo: Password: ] Password: ", :password, "*\b \b\r\n***\r\n", "***\r\n"] }

      it 'should strip only the feedback' do
        expect(stdout).to eq "\r\n***\r\n***\r\n"
      end
    end

    context 'when no newline follows the password' do
      let(:chunks) { ["Password: ", :password, "hello"] }

      it 'should not lose the output' do
        expect(stdout).to eq "hello"
        expect(handled).to eq ["hello"]
      end
    end
  end
end
