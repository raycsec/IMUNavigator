from pathlib import Path
from hashlib import sha256
import sys
import numpy as np
import torch
import torch.nn.functional as F
import coremltools as ct
checkpoint = Path(sys.argv[1])
if sha256(checkpoint.read_bytes()).hexdigest() != 'ca8cc3e15a42ec91c0cda4c63ade1b068ea92039469104b40ea63f18130e97f4':
    raise ValueError("Unexpected checkpoint")
torch.serialization.add_safe_globals([(np._core.multiarray.scalar,"numpy.core.multiarray.scalar"),np.dtype,type(np.dtype('float64')),type(np.dtype('float32'))])
w = torch.load(checkpoint,map_location="cpu",weights_only=True)["model_state_dict"]

class Unified(torch.nn.Module):
 def forward(self,packet):
    def conv(x,key,i=0,s=1):
        weight=w[f'model.{key}.{i}.weight']
        k=f'model.{key}.{i+1}.'
        y=F.conv1d(x,weight,stride=s,padding=int(weight.shape[-1])//2)
        return F.batch_norm(y,w[k+'running_mean'],w[k+'running_var'],w[k+'weight'],w[k+'bias'])
    x=packet[:,:240].reshape(1,6,40)
    x=conv(x,'input_block',s=2).relu()
    for i in range(4):
        for j in range(2):
            key=f'residual_groups.{i}.{j}'
            s=2 if i>0 and j==0 else 1
            shortcut=x if s==1 else conv(x,key+'.downsample',s=s)
            x=conv(x,key+'.convs',s=s).relu()
            x=(conv(x,key+'.convs',3)+shortcut).relu()
    x=conv(x,'resnet_post_pro').reshape(1,384)
    states=[]
    for i in range(2):
        pos=240+i*256
        h=packet[:,pos:pos+128]
        c=packet[:,pos+128:pos+256]
        def proj(a,t):
            return F.linear(a,w[f'model.lstm.weight_{t}_l{i}'],w[f'model.lstm.bias_{t}_l{i}'])
        ig,fg,cg,og=(proj(x,'ih')+proj(h,'hh')).chunk(4,dim=1)
        c=fg.sigmoid()*c+ig.sigmoid()*cg.tanh()
        x=og.sigmoid()*c.tanh()
        states.extend([x,c])
    def head(k):
        base='heads.'+k+'.'
        def fc(s):
            y=x
            for i in [0,3,6]:
                name=base+'output_block1'+s+'.fcs.'+str(i)
                y=F.linear(y,w[name+'.weight'],w[name+'.bias'])
                if i!=6:y=y.relu()
            return y
        return torch.cat([fc(''),fc('_z')],dim=1)*w[base+'velocity_scale']
    return torch.cat([head('human'),head('car')]+states,dim=1)
net=Unified().eval()
z=torch.zeros(1,752)
z[:,200:240]=9.80665
for i in range(4):
 y=net(z)
 print('REFERENCE',i,y[:,:6].tolist())
 z[:,240:]=y[:,6:]
traced=torch.jit.trace(net,z)
ml=ct.convert(traced,inputs=[ct.TensorType(name='packet',shape=z.shape)],outputs=[ct.TensorType(name='readout')],convert_to='neuralnetwork',skip_model_load=True)
from coremltools.models.neural_network.quantization_utils import quantize_weights
ml=quantize_weights(ml,nbits=16)
ml.author='TartanIMU / Shibo Zhao'
ml.short_description='TartanIMU wdfix2 • body-frame human/car velocity • streaming state'
ml.save('IMUNavigator/TartanVelocity.mlmodel')
